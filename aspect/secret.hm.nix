{
  config,
  pkgs,
  lib,
  ...
}:
let
  machine = config._module.args.agentLandstripBackend == "machine";
in
rec {
  _module.args.agentLandstripBackend = lib.mkDefault "container";

  /*
    landstrip sandbox policy for CLI agent bash tool

    The agents' shell hooks select the Landstrip backend from the host
    configuration.
    Landlock-based filesystem policy has the following advantages over bind-mount path masking:
    - Does not require creation of empty files or device nodes to satisfy
      bind-mount requirement. Claude Code is bad at cleaning up after itself.
    - Does not break programs that require non-character device nodes, such
      as `libgit2`.
    - Does not break programs that require non-symlink files, such as `zsh`
      dotfiles and `/run/wrappers`, which would hard-fail on bind.

    The container runner creates user/PID/IPC namespaces, fresh /proc, and a
    minimal /dev with host /dev/shm restored. The host root is bound writable
    so Landstrip enforces ordinary file access. This protection applies even
    when Codex runs in full access or Claude Code bypasses permissions.

    The cost of this is it requires Landlock LSM in the kernel, but it seems
    to be available on all machines that I use.

    The policy below is additive:
    - Does not protect directories already protected by UNIX permissions
    - Does not protect environment variables. Use agent-specific mechanisms.

    The policy below is additive, i.e., it does not cover things that is
    already covered by UNIX permissions (e.g., root-owned files, nix store).
  */
  _module.args.landstripPolicyBase = {
    # Allow IP networking while retaining the Unix socket allowlist.
    network = {
      allowNetwork = true;
      # AF_UNIX
      allowAllUnixSockets = false;
      allowUnixSockets = [
        "/nix/var/nix/daemon-socket/socket" # nix build/eval
        "/run/user/${toString config.home.uid}/agent-browser/"
        "/tmp/" # Temporary UNIX sockets (e.g., Chrome)
      ];
    };
    filesystem = {
      /*
        Best linux apps store their secrets with portal (+ sandbox)
        Better linux apps store their secrets with service (oo7 secret service)
        Good linux apps read secrets from env (hence the need of `agenix`)
        Okay linux apps store their secrets in top-level ~ (e.g., `~/.aws`)
        Bad linux apps store their secrets in XDG base dirs (e.g., OC /connect)
        This policy assumes we don't have bad apps!
      */

      # read: allowed by default, re-allow if ancestor is denied
      denyRead = [
        "/run/user/${toString config.home.uid}/credentials" # systemd-creds
        "/run/user/${toString config.home.uid}/agenix.d" # agenix secrets

        config.home.homeDirectory # age identity key (user), okay apps secrets

        "${config.xdg.configHome}/zsh/.zsh_history"
        "${config.home.homeDirectory}/.codex/auth.json" # Devbox only
        "${config.home.homeDirectory}/.claude/.credentials.json"

        "**/.env*" # .envrc is fine since we `cat` from agenix
      ]
      ++ lib.optional machine "/dev";
      allowRead = [
        "/" # Somehow this needs to be explicit?

        config.xdg.configHome
        config.xdg.dataHome
        config.xdg.stateHome
        config.xdg.cacheHome
        "${config.home.homeDirectory}/.profile" # For `bash` warning
        "${config.home.homeDirectory}/.bash_profile" # For `bash` warning
        "${config.home.homeDirectory}/.bashrc" # For `bash` warning
        "${config.home.homeDirectory}/.gitconfig" # For `libgit2`

        "${config.home.homeDirectory}/.codex"
        "${config.home.homeDirectory}/.claude"
        "${config.home.homeDirectory}/.npm"
        "${config.home.homeDirectory}/.bun"
        "${config.home.homeDirectory}/.ansible"
        "${config.home.homeDirectory}/.codeql"
        "${config.home.homeDirectory}/.docker/buildx"

        "${config.home.homeDirectory}/Codes"
        "."
      ]
      ++ lib.optionals machine [
        "/dev/fd"
        "/dev/full"
        "/dev/null"
        "/dev/ptmx"
        "/dev/pts"
        "/dev/random"
        "/dev/shm"
        "/dev/stderr"
        "/dev/stdin"
        "/dev/stdout"
        "/dev/tty"
        "/dev/urandom"
        "/dev/zero"
      ];

      # write: denied by default, re-deny if ancestor is allowed
      allowWrite = [
        "/dev/null"
        # tmux needs read/write access to PTYs.
        "/dev/pts"
        "/dev/shm"
        "/tmp"

        "/run/user/${toString config.home.uid}/agent-browser/"

        config.xdg.configHome
        config.xdg.dataHome
        config.xdg.stateHome
        config.xdg.cacheHome

        "${config.home.homeDirectory}/.codex"
        "${config.home.homeDirectory}/.claude"
        "${config.home.homeDirectory}/.npm"
        "${config.home.homeDirectory}/.bun"
        "${config.home.homeDirectory}/.ansible"
        "${config.home.homeDirectory}/.codeql"
        "${config.home.homeDirectory}/.docker/buildx"

        "${config.home.homeDirectory}/Codes"
        "."
      ]
      ++ lib.optionals machine [
        "/dev/ptmx"
        "/dev/tty" # Bash opens the controlling terminal read-write.
      ];
      denyWrite = [
        # Agent local settings (may disable sandbox next session)
        ".claude/settings.json"
        ".claude/settings.local.json"
        "${config.home.homeDirectory}/.gemini/config/hooks.json"
        "${config.home.homeDirectory}/.gemini/config/plugins.json"
        "${config.home.homeDirectory}/.gemini/config/skills.json"
        "${config.home.homeDirectory}/.gemini/antigravity-cli/settings.json"

        # rc-style script (except shell since they source from nix store)
        "**/.git/commondir" # CVE-2026-?
        # "**/.envrc"
      ]
      ++
        lib.concatMap
          (dir: [
            "**/${dir}/hooks.json"
            "**/${dir}/plugins.json"
            "**/${dir}/skills.json"
            "**/${dir}/plugins/**/hooks.json"
          ])
          [
            ".agents"
            ".agent"
            "_agents"
            "_agent"
          ];
    };
  };

  # Materialized policy shared by agent shell-tool wrappers.
  _module.args.landstripPolicyFile =
    (pkgs.formats.json { }).generate "agent-landstrip-policy.json"
      _module.args.landstripPolicyBase;

  # Keep the policy in a file so wrapped commands retain their original stdin.
  _module.args.mkAgentLandstripRunner =
    policyFile:
    pkgs.writeShellScript "agent-landstrip-run" ''
      if [ "$#" -eq 0 ]; then
        printf '%s\n' "landstrip runner: missing command" >&2
        exit 64
      fi

      ${
        if machine then
          ''
            exec ${lib.getExe pkgs.landstrip} run --backend machine -p ${policyFile} -- "$@"
          ''
        else
          ''
            # Delegate ordinary file access to Landstrip. Mount the minimal
            # /dev and fresh /proc after the root bind, restoring only host
            # shared memory beneath /dev.
            exec ${lib.getExe pkgs.bubblewrap} \
              --new-session --die-with-parent \
              --unshare-user --unshare-pid --unshare-ipc \
              --bind / / \
              --dev /dev \
              --bind-try /dev/shm /dev/shm \
              --proc /proc \
              --cap-drop ALL \
              -- ${lib.getExe pkgs.landstrip} run --backend container -p ${policyFile} -- \
              ${lib.getExe pkgs.tini} -s -- "$@"
          ''
      }
    '';

  # Bash hook shared by Codex, Claude Code, and opt-in profiles. Keep it beside the
  # Landstrip policy inputs it wraps so consumers only provide the selected
  # materialized policy and presentation details.
  _module.args.mkAgentBashLandstripHook =
    {
      policyFile,
      scriptName,
      statusMessage,
    }:
    {
      matcher = "^Bash$";
      hooks = [
        {
          type = "command";
          command = "${pkgs.writeShellScript scriptName ''
            deny() {
              printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Landstrip wrap hook failed; refusing to run unsandboxed"}}'
              exit 0
            }

            result="$(${lib.getExe pkgs.jq} -c \
              --arg prefix ${lib.escapeShellArg "${_module.args.mkAgentLandstripRunner policyFile} ${pkgs.bashInteractive}/bin/bash -c "} \
              'if (.tool_input | type) != "object" or (.tool_input.command | type) != "string" or .tool_input.command == "" then error("invalid Bash tool input") else .tool_input as $ti | { hookSpecificOutput: { hookEventName: "PreToolUse", permissionDecision: "allow", updatedInput: ($ti + { command: ($prefix + ($ti.command | @sh)) }) } } end' \
              2>/dev/null)" || deny
            [ -n "$result" ] || deny
            printf '%s\n' "$result"
          ''}";
          timeout = 10;
          inherit statusMessage;
        }
      ];
    };
}
