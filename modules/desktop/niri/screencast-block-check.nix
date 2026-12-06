{
  flake.modules.nixos.desktop-niri =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      blockedAppIds =
        hm:
        lib.concatMap (
          child:
          let
            rule = child.window-rule._children or [ ];
          in
          lib.optionals (lib.any (entry: entry ? block-out-from) rule) (
            lib.concatMap (entry: lib.optional (entry ? match) entry.match._props.app-id) rule
          )
        ) (hm.wayland.windowManager.niri.settings._children or [ ]);

      # app IDs are chosen by the apps and drift silently across updates;
      # an installed desktop entry is the closest build-time witness
      screencastBlockCheck =
        user: hm:
        pkgs.runCommand "niri-screencast-block-${user}"
          {
            nativeBuildInputs = [ pkgs.ripgrep ];
            patterns = lib.concatLines (blockedAppIds hm);
            passAsFile = [ "patterns" ];
          }
          ''
            for dir in ${config.system.path} ${hm.home.path}; do
              for entry in "$dir"/share/applications/*.desktop; do
                basename "$entry" .desktop
                rg --no-filename --only-matching --replace '$1' '^StartupWMClass=(.*)$' "$entry" || true
              done
            done | sort -u > candidates

            stale=0
            while IFS= read -r pattern; do
              if ! rg --quiet -- "$pattern" candidates; then
                echo "no installed desktop entry has an app ID matching: $pattern"
                stale=1
              fi
            done < "$patternsPath"
            if [ "$stale" = 1 ]; then
              echo "fix the block-out-from rule; confirm the real ID with: niri msg windows"
              exit 1
            fi
            touch $out
          '';
    in
    {
      system.checks = lib.mapAttrsToList screencastBlockCheck (
        lib.filterAttrs (_: hm: hm.wayland.windowManager.niri.enable) config.home-manager.users
      );
    };
}
