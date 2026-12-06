{ blockOutFromScreencast, ... }:
{
  flake.modules.homeManager.browser =
    { pkgs, lib, ... }:
    let
      mkChromiumApp =
        name: url:
        pkgs.writeShellApplication {
          inherit name;
          text = ''
            exec ${lib.getExe pkgs.ungoogled-chromium} \
              --profile-directory=Default \
              --app=${lib.escapeShellArg url} \
              "$@"
          '';
        };

      chromium-novpn = pkgs.writeShellApplication {
        name = "chromium-novpn";
        text = ''
          exec /run/wrappers/bin/mullvad-exclude \
            ${lib.getExe pkgs.ungoogled-chromium} \
            --user-data-dir="$HOME/.local/share/chromium-novpn" \
            --class=chromium-novpn \
            "$@"
        '';
      };

      tailscale-ui = mkChromiumApp "tailscale-ui" "https://login.tailscale.com/admin/machines";

      tailscale-icon = pkgs.fetchurl {
        name = "tailscale.svg";
        url = "https://raw.githubusercontent.com/tailscale/tailscale/53a0d659afa51835dd7a9283873cca44261454f8/client/systray/tailscale.svg";
        hash = "sha256-PjxdnMu1pgIfeTctGkiqQiboDgha9RQe354K03/qoNg=";
      };
    in
    {
      home.packages = [
        pkgs.ungoogled-chromium
        chromium-novpn
        tailscale-ui
      ];

      xdg.desktopEntries = {
        chromium-novpn = {
          name = "Chromium (no VPN)";
          genericName = "Web Browser";
          exec = "${lib.getExe chromium-novpn} %U";
          icon = "chromium";
          categories = [
            "Network"
            "WebBrowser"
          ];
          settings.StartupWMClass = "chromium-novpn";
        };

        # chromium derives native Wayland app IDs from the URL and profile;
        # matching the desktop filename gives deterministic icon association
        "chrome-login.tailscale.com__admin_machines-Default" = {
          name = "Tailscale";
          genericName = "Tailscale Admin Console";
          exec = lib.getExe tailscale-ui;
          icon = tailscale-icon;
          categories = [
            "Network"
          ];
        };
      };

      xdg.mimeApps = {
        enable = true;
        defaultApplications = {
          "text/html" = "chromium-browser.desktop";
          "x-scheme-handler/http" = "chromium-browser.desktop";
          "x-scheme-handler/https" = "chromium-browser.desktop";
        };
      };

      # keep private application windows out of screencasts
      wayland.windowManager.niri.settings._children =
        blockOutFromScreencast [
          "^chrome-login\\.tailscale\\.com__admin_machines-Default$"
        ]
        ++ [
          {
            window-rule._children = [
              {
                match._props = {
                  app-id = "^chromium-browser$";
                  title = "Syncthing - Chromium$";
                };
              }
              { block-out-from = "screencast"; }
            ];
          }
        ];

      ephemeralRoot.persist.directories = [
        ".config/chromium"
      ];
    };
}
