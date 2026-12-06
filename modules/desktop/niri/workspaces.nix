{ haskellScript, ... }:
{
  haskellScripts = {
    niri-workspace-spread = {
      src = ./workspace-spread.hs;
      completions = false;
      libraries =
        hp: with hp; [
          aeson
          async
          bytestring
          containers
          network
          text
        ];
    };
    fake-niri = {
      src = ./workspace-spread-test.hs;
      completions = false;
      libraries =
        hp: with hp; [
          aeson
          bytestring
          network
        ];
    };
  };

  perSystem =
    { pkgs, ... }:
    {
      checks.niri-workspace-spread = pkgs.runCommand "niri-workspace-spread-check" { } ''
        export NIRI_SOCKET=$PWD/niri.sock
        ${haskellScript pkgs "fake-niri"}/bin/fake-niri &
        fake=$!
        while [ ! -S "$NIRI_SOCKET" ] && kill -0 "$fake"; do sleep 0.1; done
        ${haskellScript pkgs "niri-workspace-spread"}/bin/niri-workspace-spread &
        wait "$fake"
        touch $out
      '';
    };

  flake.modules.homeManager.desktop-niri =
    { pkgs, lib, ... }:
    let
      names = map toString (lib.range 1 9);
    in
    {
      wayland.windowManager.niri.settings = {
        _children = map (name: { workspace = name; }) names;

        binds = lib.mergeAttrsList (
          map (name: {
            "Mod+${name}".focus-workspace = name;
            "Mod+Shift+${name}".move-column-to-workspace = name;
          }) names
        );
      };

      systemd.user.services.niri-workspace-spread = {
        Unit = {
          Description = "Spread numbered niri workspaces across monitors";
          PartOf = [ "graphical-session.target" ];
          After = [ "graphical-session.target" ];
          StartLimitIntervalSec = 0;
        };
        Service = {
          ExecStart = "${haskellScript pkgs "niri-workspace-spread"}/bin/niri-workspace-spread";
          Restart = "on-failure";
          RestartSec = 1;
        };
        Install.WantedBy = [ "graphical-session.target" ];
      };
    };
}
