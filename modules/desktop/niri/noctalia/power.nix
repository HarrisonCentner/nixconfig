{
  flake.modules.homeManager.noctalia-shell =
    { pkgs, lib, ... }:
    {
      # a profile hold reverts to the prior profile when the holder exits
      systemd.user.services.lock-power-saver = {
        Unit.Description = "Hold the power-saver profile while the session is locked";
        Service.ExecStart = "${lib.getExe' pkgs.power-profiles-daemon "powerprofilesctl"} launch -p power-saver -r session-locked -- ${lib.getExe' pkgs.coreutils "sleep"} infinity";
      };

      programs.noctalia.settings = {
        hooks = {
          session_locked = "systemctl --user start lock-power-saver.service";
          session_unlocked = "systemctl --user stop lock-power-saver.service";
        };

        widget.battery = {
          display_mode = "graphic";
          # Without a label the charging bolt is drawn inside the body in
          # the fill color, where it is invisible.
          show_label = true;
        };
      };
    };
}
