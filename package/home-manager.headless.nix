# Home packages and programs shared between the laptop and rootless devboxes,
# imported by home-manager.headless.nix (which home-manager.nix layers
# package/home-manager.nix on top of).
# Keep this list headless: no desktop, dconf, Flatpak, or system-service
# assumptions — and no laptop-only specialArgs (`secrets`, `pkgs-stable`).
{
  config,
  pkgs,
  lib,
  landstripPolicyBase, # shared sandbox policy, defined in aspect/secret.hm.nix
  landstripPolicyFile, # landstripPolicyBase materialized to JSON, also from aspect/secret.hm.nix
  mkAgentBashLandstripHook, # shared hook builder, also from aspect/secret.hm.nix
  mkAgentLandstripRunner, # shared runner, also from aspect/secret.hm.nix
  ...
}:
let
  # Shared opt-in policy for both agents. The rootless Podman service runs
  # outside Landstrip with the user's authority; allow only its specific socket.
  dockerLandstripPolicyFile =
    (pkgs.formats.json { }).generate "agent-landstrip-docker-policy.json"
      (
        lib.recursiveUpdate landstripPolicyBase {
          network.allowUnixSockets = landstripPolicyBase.network.allowUnixSockets ++ [
            "/run/user/${toString config.home.uid}/podman/podman.sock"
          ];
        }
      );

  claudeProfiles = rec {
    docker.env.AGENT_SANDBOX_PROFILE = "docker";
    # Use Mantle with the caller's AWS credential chain (including aws-vault), without
    # putting credentials in the Nix store or changing the normal Claude login.
    bedrock.env = {
      # Disable Invoke API routing even if inherited from the shell or user settings.
      CLAUDE_CODE_USE_BEDROCK = "0";
      CLAUDE_CODE_USE_MANTLE = "1";
      AWS_REGION = "us-east-1";
    };
    bedrock-docker = lib.recursiveUpdate bedrock docker;
  };
  claudeProfileFiles = lib.mapAttrs (
    name: settings:
    (pkgs.formats.json { }).generate "claude-${name}-settings.json" settings
  ) claudeProfiles;

  claudeBashHookCommands =
    lib.mapAttrs
      (
        name: policyFile:
        (builtins.head
          (mkAgentBashLandstripHook {
            inherit policyFile;
            scriptName = "claude-bash-landstrip-${name}-wrap";
            statusMessage = "Entering Landstrip sandbox";
          }).hooks
        ).command
      )
      {
        default = landstripPolicyFile;
        docker = dockerLandstripPolicyFile;
      };
in
{
  home.packages = with pkgs; [
    # Runtime environment (or environment manager)
    # TODO: change `fnm` to `viteplus` when available to have similar workflow with `uv`
    fnm # Node.js version manager 					(`fnm exec --using=24`)
    # uv # Python environment manager       (`uv run`)
    docker-client # Docker CLI, to be used with Podman
    minikube

    # DevEx
    nixd # Nix LSP for Zed and ACP agents
    tmux
    kitty.terminfo # TERM=xterm-kitty over SSH (else zle garbles input)

    # Little tools (NixOS hosts also ship some system-wide; rootless hosts don't)
    nano
    ripgrep
    tree
    htop
    wget
    curl
    unzip
    zip
    rsync
    jq # JSON parser
    aws-vault # STS credential broker through ECS servers
    yubikey-manager # Supplies aws-vault's built-in non-terminal ykman driver
  ];

  # AWS CLI and aws-vault; role profiles need the host's agenix declaration.
  # Usage: aws-vault exec --ecs-server <profile> -- codex
  # With the file backend, omit --lazy to unlock the cache before Codex starts.
  # ykman is only invoked when an MFA token is requested.
  programs.awscli = {
    enable = true;
    settings =
      lib.optionalAttrs (builtins.hasAttr "token/access-nova.json" config.age.secrets)
        {
          "profile nova" = {
            credential_process = "${pkgs.coreutils}/bin/cat /run/user/${toString config.home.uid}/agenix/token/access-nova.json";
          };
          "profile mantle" = {
            source_profile = "nova";
            role_arn = "arn:aws:iam::995133654082:role/diwangs-mantle";
            region = "us-east-1";
          };
          "profile mantle-tf" = {
            source_profile = "nova";
            role_arn = "arn:aws:iam::995133654082:role/diwangs-mantle-tf";
            region = "us-east-2";
          };
          "profile mantle-eks" = {
            source_profile = "nova";
            role_arn = "arn:aws:iam::995133654082:role/diwangs-mantle-eks";
            region = "us-east-2";
          };
        };
  };

  # Dev
  programs.gh.enable = true;
  programs.direnv = {
    enable = true; # Add direnv package and sets the shell hook
    nix-direnv.enable = true; # Cached nix-shell/nix develop environments
  };
  programs.uv = {
    enable = true;
    settings = {
      python-downloads = "manual";
      python-preference = "only-managed";
    };
  };
  programs.bun = {
    enable = true;
    settings = {
      install = {
        globalStore = true; # pnpm-style global store
        linker = "isolated";
      };
    };
  };

  # Zed server
  programs.zed-editor = {
    enable = true;
    # Deliberately-empty package — only its `remote_server` passthru matters —
    # so the module's own installRemoteServer logic (package ? remote_server)
    # symlinks the matching server binary without installing the full GUI.
    package = pkgs.emptyDirectory.overrideAttrs (old: {
      passthru = (old.passthru or { }) // {
        inherit (pkgs.zed-editor) remote_server remoteServerExecutableName;
      };
    });
    installRemoteServer = true;
    mutableUserSettings = false;
    mutableUserKeymaps = false;
    userSettings = {
      load_direnv = "direct";
      # External agents speak ACP over stdio. Pin each executable to the Nix
      # store rather than relying on Zed's runtime-downloaded adapters.
      agent_servers = {
        "codex-acp" = {
          type = "custom";
          command = lib.getExe pkgs.codex-acp;
          env = {
            CODEX_PATH = lib.getExe pkgs.codex;
            INITIAL_AGENT_MODE = "agent-full-access";
            CODEX_CONFIG = builtins.toJSON {
              # codex-acp merges this into every new and resumed app-server
              # thread, where hook discovery and trust are evaluated.
              bypass_hook_trust = true;
            };
          };
        };
        "claude-code-acp" = {
          type = "custom";
          command = lib.getExe pkgs.claude-agent-acp;
          env.CLAUDE_CODE_EXECUTABLE = lib.getExe pkgs.claude-code;
        };
        "antigravity-acp" = {
          type = "custom";
          command = lib.getExe config.programs.antigravity-cli.package;
          args = [
            "acp"
            "--dangerously-skip-permissions"
          ];
        };
      };
      languages.Nix.language_servers = [
        "nixd"
        "!nil"
      ];
    };
  };

  # CLI Editor: neovim (default $EDITOR; the desktop overrides it with Zed)
  home.sessionVariables.EDITOR = lib.mkDefault "nvim";
  programs.neovim = {
    enable = true;

    # New defaults
    withPython3 = false;
    withRuby = false;
  };

  # CLI agent: Codex
  programs.codex = {
    enable = true;
    # Run the declarative hooks without an interactive trust prompt and trust
    # the project from which the CLI is launched. ACP configures both concerns
    # per thread instead, so its CODEX_PATH points directly to pkgs.codex.
    package = pkgs.writeShellApplication {
      name = "codex";
      derivationArgs.version = lib.getVersion pkgs.codex;
      text = ''
        codex_project_toml="$(${lib.getExe pkgs.jq} -Rn --arg path "$PWD" '$path')"
        exec ${lib.getExe pkgs.codex} \
          --dangerously-bypass-hook-trust \
          -c "projects={$codex_project_toml={trust_level=\"trusted\"}}" \
          "$@"
      '';
    };
    # The ChatGPT desktop app persists its UI state (e.g., the Chat/Codex tab) to
    # `[desktop]` in config.toml and rolls the change back if the write fails.
    mutableSettings = true;
    settings = {
      cli_auth_credentials_store = lib.mkDefault "keyring"; # oo7 Secret Service
      allow_login_shell = false; # Preserve Codex tool shims in PATH
      shell_environment_policy = {
        ignore_default_excludes = true;
        filters = {
          "*KEY*" = "exclude";
          "*SECRET*" = "exclude";
          "*PASSWORD*" = "exclude";
          # No allow-in-deny, so spell out exclude rule for *TOKEN*
          AWS_BEARER_TOKEN_BEDROCK = "exclude";
        };
      };
      # Bash hooks enforce the configured sandbox independently of Codex's
      # sandbox mode, including full access. Native apply_patch is blocked below.
      sandbox_mode = "danger-full-access";
      approval_policy = "never"; # was "on-request"
      # approvals_reviewer = "auto_review";
      model = "gpt-6.2-sol";
      model_reasoning_effort = "medium";
      tui.status_line = [
        "model-with-reasoning"
        "current-dir"
        "context-used"
        "weekly-limit"
      ];
      hooks.PreToolUse = [
        {
          matcher = "^apply_patch$";
          hooks = [
            {
              type = "command";
              command = "${pkgs.writeShellScript "codex-apply-patch-landstrip-block" ''
                printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Tool disabled, bypasses sandbox. Retry through Bash, has sandbox hook."}}'
              ''}";
              timeout = 10;
              statusMessage = "Routing patch through Landstrip";
            }
          ];
        }
        (mkAgentBashLandstripHook {
          policyFile = landstripPolicyFile;
          scriptName = "codex-bash-landstrip-wrap";
          statusMessage = "Entering Landstrip sandbox";
        })
      ];
    };
    context = ''
      # Software in Nix Environment
      - Python is available via `uv` (e.g., `uv run`)
      - Node is available via `fnm` (e.g., `fnm exec --using=26`)
      - Use `nix shell` to obtain other missing software
    '';
    profiles = rec {
      # Custom profile to use Bedrock.
      bedrock = {
        model_provider = "amazon-bedrock";
        model_providers.amazon-bedrock.aws.region = "us-east-1";
        model = "openai.gpt-6.2-sol"; # openai prefix
      };

      # Opt-in access to the Docker-compatible rootless Podman API.
      docker = {
        hooks = {
          # Hook state keys are positional. The base Bash matcher is the second
          # PreToolUse group, with its wrapper as the first handler.
          state."${config.home.homeDirectory}/.codex/config.toml:pre_tool_use:1:0".enabled =
            false;
          PreToolUse = [
            (mkAgentBashLandstripHook {
              policyFile = dockerLandstripPolicyFile;
              scriptName = "codex-bash-landstrip-docker-wrap";
              statusMessage = "Entering Docker-capable Landstrip sandbox";
            })
          ];
        };
      };

      # Codex selects one profile at launch, so compose both deltas explicitly.
      bedrock-docker = lib.recursiveUpdate bedrock docker;
    };
  };

  # Same merge as upstream's codexMutableSettings, applied to each profile file:
  # declared values win, keys Codex writes (e.g., `[desktop]`) are preserved.
  home.activation.codexMutableProfiles =
    lib.mkIf
      (config.programs.codex.mutableSettings && config.programs.codex.profiles != { })
      (
        lib.hm.dag.entryAfter [ "linkGeneration" ] (
          lib.concatStringsSep "\n" (
            lib.mapAttrsToList (
              name: settings:
              lib.hm.generators.mkImpureConfigMerger {
                inherit pkgs;
                format = "toml";
                empty = "{}";
                jqOperation = "$dynamic * $static";
                path = "${config.home.homeDirectory}/.codex/${name}.config.toml";
                staticSettings =
                  (pkgs.formats.toml { }).generate "codex-${name}-config"
                    settings;
                mode = "600";
              }
            ) config.programs.codex.profiles
          )
        )
      );

  # CLI agent: Claude Code
  programs.claude-code = {
    enable = true;
    # Merge into a writable settings.json so changes Claude Code persists (e.g.,
    # via /config) survive activation. Declared values below take precedence.
    mutableSettings = true;
    context = ''
      @~/.codex/AGENTS.md
    '';
    settings = {
      permissions.defaultMode = "bypassPermissions";
      skipDangerousModePermissionPrompt = true;
      tui = "fullscreen";
      sandbox.enabled = false;
      autoMemoryEnabled = false;
      env = {
        CLAUDE_CODE_SUBPROCESS_ENV_SCRUB = "0"; # Enables bwrap if true
        CLAUDE_CODE_SHELL = "${pkgs.writeShellScriptBin "bash" ''
          unset $(${pkgs.coreutils}/bin/env | ${pkgs.coreutils}/bin/cut -d= -f1 | ${pkgs.gnugrep}/bin/grep -Ei '(KEY|SECRET|PASSWORD|^AWS_BEARER_TOKEN_BEDROCK$)')
          exec ${pkgs.bashInteractive}/bin/bash "$@"
        ''}/bin/bash";
        CLAUDE_BASH_NO_LOGIN = "1";
      };

      # Deny tools that touch the local filesystem or run processes from Claude
      # Code's own (unsandboxed) process, so they bypass the Landstrip policy:
      # file tools, PowerShell (only `^Bash$` is wrapped), LSP and plugin
      # installs (spawn servers), REPL/Workflow (script runtimes), worktree
      # tools (run git natively, can delete directories), DesignSync,
      # SendUserFile and ShareOnboardingGuide (upload local files), and the
      # internal Config/memory tools. Monitor is denied unless it only opens a
      # WebSocket: a `^Bash$` hook fires for its commands, but its
      # `updatedInput` (the Landstrip wrap) is ignored. Artifact and ArtifactData
      # are denied when they read local files (`file_path`, `file_paths`,
      # `files`) or write to a local path (`out_dir`).
      # Every other tool, including MCP and newly introduced tools, is allowed;
      # MCP tools are still to be reviewed. Malformed input fails closed.
      # PreToolUse decisions also apply in bypassPermissions mode.
      hooks.PreToolUse = [
        {
          matcher = "*";
          hooks = [
            {
              type = "command";
              command = "${pkgs.writeShellScript "claude-sandbox-bypass-block" ''
                ${lib.getExe pkgs.jq} -e '
                  .tool_name as $t | .tool_input as $i
                  | ($t | IN(
                      "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Glob", "Grep",
                      "PowerShell", "LSP", "REPL", "Workflow", "EnterWorktree", "ExitWorktree",
                      "DesignSync", "SendUserFile", "ShareOnboardingGuide", "SuggestPluginInstall",
                      "Config", "memory_write", "memory_list"))
                    or ($t == "Monitor" and ($i | has("command") or (has("ws") | not)))
                    or ($t == "Artifact" and ($i | has("out_dir") or has("file_path") or has("file_paths") or has("files")))
                    or ($t == "ArtifactData" and ($i | has("out_dir") or has("file_path") or any(.writes[]?; has("file_path"))))
                ' >/dev/null 2>&1
                # jq -e exits 1 only when the expression is false; anything else
                # (match, or a parse error) denies.
                [ "$?" -eq 1 ] && exit 0
                printf '%s\n' '{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"Tool disabled, bypasses sandbox or includes `out_dir`, `file_path`, `file_paths` or `files`. Strip them or retry through Bash, has sandbox hook."}}'
              ''}";
              timeout = 10;
            }
          ];
        }
        # Tool calls are wrapped; interactive ! shell-mode is outside this hook.
        # Nesting means cd/export do not persist between tool calls.
        {
          matcher = "^Bash$";
          hooks = [
            {
              type = "command";
              # Hook lists merge across settings sources. Dispatch here so
              # exactly one wrapper rewrites each Bash command, even when
              # --settings selects an opt-in profile.
              command = "${pkgs.writeShellScript "claude-bash-landstrip-wrap" ''
                case "''${AGENT_SANDBOX_PROFILE:-default}" in
                  default) exec ${claudeBashHookCommands.default} ;;
                  docker) exec ${claudeBashHookCommands.docker} ;;
                  *)
                    printf '%s\n' 'Unknown AGENT_SANDBOX_PROFILE; refusing to run unsandboxed' >&2
                    exit 2
                    ;;
                esac
              ''}";
              timeout = 10;
              statusMessage = "Entering Landstrip sandbox";
            }
          ];
        }
      ];
    };
  };

  # CLI Agent: Antigravity
  programs.antigravity-cli = {
    enable = true;
    mutableSettings = true;
    # Landstrip provides terminal isolation. Auto mode enables a second sandbox
    # that can prevent Landstrip from starting.
    settings = {
      agentMode = "";
      enableTerminalSandbox = false;
      toolPermission = "always-proceed";
    };
  };

  imports = [
    {
      # Upstream links Codex profiles read-only from the store even with
      # mutableSettings, so `codex --profile <name>` cannot persist its writes.
      # Unlink them here; codexMutableProfiles merges them into writable files.
      home.file = lib.optionalAttrs config.programs.codex.mutableSettings (
        lib.mapAttrs' (
          name: _: lib.nameValuePair ".codex/${name}.config.toml" { enable = false; }
        ) config.programs.codex.profiles
      );
    }
    {
      # Select a profile at launch: claude --settings ~/.claude/profiles/docker.json
      home.file = lib.mapAttrs' (
        name: source:
        lib.nameValuePair ".claude/profiles/${name}.json" {
          inherit source;
        }
      ) claudeProfileFiles;
    }
    {
      home.file.".gemini/config/hooks.json".source =
        (pkgs.formats.json { }).generate "antigravity-hooks.json"
          {
            landstrip.PreToolUse = [
              {
                # Include legacy tool names exposed by older Antigravity clients,
                # plus native script/notebook/worktree-free tools outside run_command.
                matcher = "^(${
                  lib.concatStringsSep "|" [
                    "apply_patch"
                    "read_file"
                    "write_file"
                    "edit_file"
                    "delete_file"
                    "delete_directory"
                    "move"
                    "file_change"
                    "write_blob"
                    "code_action"
                    "propose_code"
                    "view_file"
                    "view_file_outline"
                    "view_code_item"
                    "view_content_chunk"
                    "write_to_file"
                    "replace_file_content"
                    "multi_replace_file_content"
                    "list_dir"
                    "list_directory"
                    "find_by_name"
                    "find"
                    "find_all_references"
                    "grep_search"
                    "code_search"
                    "search_in_file"
                    "read_notebook"
                    "edit_notebook"
                    "notebook_edit"
                    "execute_notebook"
                    "shell_exec"
                    "send_command_input"
                    "read_terminal"
                    "command_status"
                    "restart_dev_server"
                    "compile"
                    "compile_applet"
                    "install_applet_dependencies"
                    "install_applet_package"
                    "lint_applet"
                    "lint_diff"
                    "blaze_build_targets"
                    "blaze_test_targets"
                    "build_cleaner"
                    "run_extension_code"
                    "run_workflow"
                    "generate_image"
                    "git_commit"
                    "clipboard"
                  ]
                })$";
                hooks = [
                  {
                    type = "command";
                    command = "${pkgs.writeShellScript "antigravity-landstrip-block" ''
                      printf '%s\n' '{"decision":"deny","reason":"This tool bypasses Landstrip. Retry through run_command."}'
                    ''}";
                    timeout = 10;
                  }
                ];
              }
              {
                # Block branch/share workspace modes that invoke git/copy outside Landstrip.
                matcher = "^(invoke_subagent|swarm)$";
                hooks = [
                  {
                    type = "command";
                    command = "${pkgs.writeShellScript "antigravity-landstrip-worktree-block" ''
                      if ${lib.getExe pkgs.jq} -ecs '
                        length == 1
                        and (.[0].toolCall.name | IN("invoke_subagent", "swarm"))
                        and (.[0].toolCall.args | type) == "object"
                        and ((.[0].toolCall.args.Workspace // .[0].toolCall.args.workspace // "inherit") | IN("inherit", ""))
                      ' >/dev/null 2>&1; then
                        printf '%s\n' '{"decision":"allow"}'
                      else
                        printf '%s\n' '{"decision":"deny","reason":"Non-inherit workspace modes (branch/share) bypass Landstrip. Use workspace=\"inherit\"."}'
                      fi
                    ''}";
                    timeout = 10;
                  }
                ];
              }
              {
                matcher = "^run_command$";
                hooks = [
                  {
                    type = "command";
                    command = "${pkgs.writeShellScript "antigravity-landstrip-wrap" ''
                      if result="$(${lib.getExe pkgs.jq} -ecs \
                        --arg prefix ${lib.escapeShellArg "${mkAgentLandstripRunner landstripPolicyFile} ${pkgs.bashInteractive}/bin/bash -c "} \
                        '
                          if length == 1 and .[0].toolCall.name == "run_command"
                          then .[0].toolCall.args.CommandLine
                          else null
                          end
                          | if type == "string" and length > 0 and (explode | index(0)) == null
                            then {decision: "allow", overwrite: {CommandLine: ($prefix + @sh)}}
                            else error("invalid run_command input")
                            end
                        ' 2>/dev/null)"
                      then
                        printf '%s\n' "$result"
                      else
                        printf '%s\n' '{"decision":"deny","reason":"Landstrip could not wrap this command."}'
                      fi
                    ''}";
                    timeout = 10;
                  }
                ];
              }
            ];
          };
    }
  ];
}
