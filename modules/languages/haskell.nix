{
  flake.modules = {
    homeManager.haskell =
      { pkgs, ... }:
      {
        home.packages = [
          pkgs.haskellPackages.cabal-install
          pkgs.haskell.compiler.ghc912
          pkgs.haskell-language-server
        ];
      };
  };
}
