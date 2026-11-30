{
  perSystem =
    { pkgs, config, ... }:
    {
      devShells.default = pkgs.mkShell {
        packages = [
          (pkgs.haskellPackages.ghcWithPackages (
            h: with h; [
              turtle
              tomland
              yaml
              base64-bytestring
              aeson
            ]
          ))
          pkgs.haskellPackages.fourmolu
        ]
        ++ [
          # stdenv's non-interactive bash lacks progcomp; tools that
          # shell out to compgen for completion need this to shadow it
          pkgs.bashInteractive
          config.packages.verify
        ];
      };
    };
}
