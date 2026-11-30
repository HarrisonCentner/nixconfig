{
  flake.modules.nixos.desktop-gnome =
    { pkgs, lib, ... }:
    {

      services = {
        desktopManager.gnome.enable = true;
        displayManager.gdm.enable = true;
        gnome.at-spi2-core.enable = lib.mkForce false;
        speechd.enable = false;
        xserver.enable = true;
      };

      environment.gnome.excludePackages = with pkgs; [
        cheese # photo booth
        eog # image viewer
        epiphany # web browser
        file-roller # archive manager
        geary # email client
        gedit # text editor
        orca # gnome screen reader
        seahorse # password manager
        simple-scan # document scanner
        yelp # help viewer

        gnome-calculator
        gnome-calendar
        gnome-characters
        gnome-connections
        gnome-contacts
        gnome-font-viewer
        gnome-logs
        gnome-maps
        gnome-music
        gnome-photos
        gnome-screenshot
        gnome-system-monitor
        gnome-text-editor
        gnome-tour # tour app
        gnome-weather # (displays fahrenheit incorrectly even after updating org.gnome.GWeather4.temperature-unit)
      ];
    };
  flake.modules.homeManager.desktop-gnome =
    { pkgs, ... }:
    {
      home.packages = [
        # gnome won't let me completely control my screen brightness
        pkgs.brightnessctl
      ];
    };
}
