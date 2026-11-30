{
  flake.modules = {
    homeManager.languages.typescript =
      { pkgs, ... }:
      {
        home.packages = [
          pkgs.nodejs
        ];
      };
  };
}
