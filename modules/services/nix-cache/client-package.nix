{
  perSystem =
    { pkgs, lib, ... }:
    {
      packages.niks3-skip-upstream =
        assert lib.assertMsg (
          pkgs.niks3.version == "1.19.0"
        ) "niks3 changed: rebase skip-upstream.patch and bump the niks3 input with it";
        pkgs.niks3.overrideAttrs (old: {
          pname = "niks3-skip-upstream";
          patches = (old.patches or [ ]) ++ [ ./skip-upstream.patch ];
          doCheck = true;
          checkPhase = ''
            runHook preCheck
            go test ./client -run TestUpstreamFilter -v
            runHook postCheck
          '';
        });
    };
}
