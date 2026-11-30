{ appleColorEmoji, ... }:
{
  flake.modules.nixos.desktop =
    { pkgs, ... }:
    {
      fonts = {
        fontconfig = {
          enable = true;
          defaultFonts.emoji = [ "Apple Color Emoji" ];
          localConf = ''
            <match target="pattern">
              <test name="family"><string>Noto Color Emoji</string></test>
              <edit name="family" mode="assign" binding="same"><string>Apple Color Emoji</string></edit>
            </match>
          '';
        };
        packages = with pkgs; [
          noto-fonts-cjk-sans
          noto-fonts-cjk-serif
          (appleColorEmoji pkgs)
        ];
      };
    };

  flake.modules.homeManager.desktop =
    { pkgs, ... }:
    {
      home.packages = [
        pkgs.nerd-fonts.fira-code
      ];
    };
}
