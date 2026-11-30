{
  flake.modules = {
    homeManager.languages.typst =
      { pkgs, ... }:
      {
        home.packages = [
          pkgs.typst
        ];
      };
  };
}
