{
  flake.modules.homeManager.shell-host =
    { pkgs, ... }:
    {
      home.packages = [
        pkgs.weathr
      ];
      programs = {
        fastfetch = {
          enable = true;
        };
      };
    };
}
