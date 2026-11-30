{
  flake.modules = {
    homeManager.nix =
      { pkgs, ... }:
      {
        home.packages = [
          pkgs.nixd
        ];
      };
  };
}
