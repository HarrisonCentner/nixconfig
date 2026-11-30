{
  flake.modules.homeManager.everyday =
    { pkgs, ... }:
    {
      nixpkgs.config.allowUnfree = true;
      home.packages = [
        pkgs.gnome-maps
      ];
    };
}
