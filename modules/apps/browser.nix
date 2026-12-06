{ blockOutFromScreencast, ... }:
{
  flake.modules.nixos.browser =
    { lib, ... }:
    let
      webStore = "https://clients2.google.com/service/update2/crx";
      extensions = {
        claude = {
          id = "fcoeoabgfenejglbffodgkkbkcdhcgfn";
          updateUrl = webStore;
        };
        onepassword = {
          id = "aeblfdkhhhdcdjpifhhbdiojplfjncoa";
          updateUrl = webStore;
        };
        vimium = {
          id = "dbepggeogbaibhgnhhndojpepiihcmeb";
          updateUrl = webStore;
        };
        ublock-origin = {
          id = "fkgkibajhfbepljeaefdnfnegdcjomkh";
          updateUrl = "https://cdn.jsdelivr.net/gh/gorhill/uBlock@master/dist/chromium/update.xml";
        };
        chromium-web-store = {
          id = "ocaahdebbfolfmndjeplogmgcagdmblk";
          updateUrl = "https://raw.githubusercontent.com/NeverDecaf/chromium-web-store/master/updates.xml";
        };
      };
    in
    {
      programs.chromium = {
        enable = true;
        extensions = lib.mapAttrsToList (_: e: "${e.id};${e.updateUrl}") extensions;
        defaultSearchProviderEnabled = true;
        defaultSearchProviderSearchURL = "https://duckduckgo.com/?q={searchTerms}";
        defaultSearchProviderSuggestURL = "https://duckduckgo.com/ac/?q={searchTerms}&type=list";
        extraOpts = {
          DefaultSearchProviderName = "DuckDuckGo";
          RestoreOnStartup = 1;
          BrowserThemeColor = "#87BA81";
          ExtensionSettings.${extensions.onepassword.id}.toolbar_pin = "force_pinned";
        };
      };
    };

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
