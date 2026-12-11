# Flatpak packages: synchronized in cloud, or official version of packages that
# supposed to be in home-manager

{
  config,
  lib,
  pkgs,
  flakepak,
  firefox-addons,
  ...
}:
let
  # Apps that need the real X11 socket (not fallback-x11) to open.
  # The global override (nixos.nix) is Wayland-only and drops x11, so re-grant
  # it per-app here. This wins over the global `!x11` for these apps.
  needsX11 = [
    "com.bitwarden.desktop"
    "com.valvesoftware.Steam"

    "com.discordapp.Discord"
  ];

  # Apps that need the Secret Service (oo7) instead of the Secret Portal.
  # The global override sets `org.freedesktop.secrets=none`, so re-grant `talk`
  # per-app here.
  needsSecretService = [
    "im.riot.Riot"
  ];

  # Build `{ "<app>" = value; ... }` for every app in `apps`.
  forApps = apps: value: lib.genAttrs apps (_: value);
in
{
  services.flatpak = {
    packages = [
      # Cloud
      "com.bitwarden.desktop" # Official!
      "com.valvesoftware.Steam"

      # Gossip
      "com.discordapp.Discord" # Official!
      "im.riot.Riot"

      # Local media (install via flatpak only if official for faster update)
      "md.obsidian.Obsidian" # Official!
    ];

    # Per-app overrides, layered additively on top of the Wayland-only global
    # override: each entry re-grants only what that app needs. `recursiveUpdate`
    # is safe here because the categories touch disjoint keys (Context.sockets
    # vs Session Bus Policy), so no leaf list is ever clobbered.
    overrides = lib.foldl' lib.recursiveUpdate { } [
      (forApps needsX11 { Context.sockets = [ "x11" ]; })
      (forApps needsSecretService {
        "Session Bus Policy"."org.freedesktop.secrets" = "talk";
      })

      # Misc one-off policies
      {
        # riot: permission to check power state
        "im.riot.Riot"."System Bus Policy"."org.freedesktop.UPower" = "talk";
      }
    ];
  };

  flakepak = {
    packages = [
      # Official GNOME apps
      "org.gnome.Firmware"
      "org.gnome.Calculator"
      "io.github.kolunmi.Bazaar"

      # Cloud
      "com.spotify.Client" # Official-ish (from Snapstore)

      # Gossip
      "com.slack.Slack" # Official-ish (from Snapstore)
      "in.cinny.Cinny" # Official
      "org.signal.Signal"
      "us.zoom.Zoom"

      # Local media (official-only, for better supply-chain)
      {
        appId = "app.zen_browser.zen"; # Official!
        # Add-ons managed in every Zen profile through AutoConfig
        unmaintainedExtensions."app.zen_browser.zen.systemconfig" =
          (flakepak.lib.mkLib pkgs).mkFirefoxSystemConfig
            {
              addons = with firefox-addons.packages.${pkgs.stdenv.hostPlatform.system}; [
                {
                  package = ublock-origin;
                  privateBrowsing = true;
                }
                {
                  package = startpage-private-search;
                  privateBrowsing = true;
                }
                bitwarden
              ];
            };
      }
      "com.moonlight_stream.Moonlight" # Official
      {
        appId = "io.github.celluloid_player.Celluloid"; # Official
        # Default to mpv hardware decoding (Preferences > Extra mpv options)
        gsettings."io.github.celluloid-player.Celluloid".mpv-options = "--hwdec=auto";
      }
    ];
    overrides =
      let
        global = config.services.flatpak.overrides.settings.global;
        withX11 = lib.recursiveUpdate global {
          Context.sockets = lib.remove "!x11" global.Context.sockets ++ [ "x11" ];
        };
      in
      forApps [
        "app.zen_browser.zen"
        "com.moonlight_stream.Moonlight"
        "in.cinny.Cinny"
        "io.github.celluloid_player.Celluloid"
        "org.signal.Signal"
        "org.gnome.Calculator"
        "io.github.kolunmi.Bazaar"
        "org.gnome.Firmware"
      ] global
      // forApps [
        "com.slack.Slack"
        "com.spotify.Client"
        "us.zoom.Zoom"
      ] withX11;
  };
}
