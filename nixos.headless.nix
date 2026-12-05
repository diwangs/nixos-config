# Portable system profile for headless NixOS guests. It is a strict subset of
# the laptop: nixos.nix imports this file and adds the desktop on top.
# Requires the home-manager NixOS module, loaded per host in flake.nix.
{
  config,
  agenix,
  ...
}:
{
  imports = [
    agenix.nixosModules.default

    ./aspect/locale.nix
    ./aspect/user.nix
    ./aspect/secret.nix
    ./aspect/shell.nix
    ./aspect/virtualisation.nix

    ./package/nixos.headless.nix
  ];

  # Shell + headless packages/agents; the laptop's home-manager.nix extends it
  home-manager.users.diwangs.imports = [ ./home-manager.headless.nix ];

  # Keep the kernel output to avoid kernel build across garbage collections.
  system.extraDependencies = [ config.boot.kernelPackages.kernel.out ];

  nix.settings.experimental-features = [
    "nix-command"
    "flakes"
  ];
  # Skip the global registry download; nixosSystem already pins `nixpkgs` in
  # the system registry. Also avoids Nix's PID-named temp symlink in
  # ~/.cache/nix colliding with stale ones under the agent PID namespace.
  nix.settings.flake-registry = "";
  nixpkgs.overlays = [
    (import ./package/overlay/landstrip/overlay.nix)
    # oo7 → git main (aws-vault content type + portal token fixes). See
    # package/overlay/oo7.nix.
    (import ./package/overlay/oo7.nix)
    # (import ./package/overlay/codex/overlay.nix)
    # (import ./package/overlay/codex-acp/overlay.nix)
  ];
  security.apparmor.enable = true;
}
