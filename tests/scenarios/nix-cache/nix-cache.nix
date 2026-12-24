{ inputs, ... }:
{
  perSystem =
    {
      config,
      pkgs,
      lib,
      system,
      ...
    }:
    let
      common = import "${inputs.niks3}/nix/checks/common.nix" { inherit pkgs; };
      patched = lib.getExe' config.packages.niks3-skip-upstream "niks3";
      stock = lib.getExe' pkgs.niks3 "niks3";

      # the last two reference the first
      paths = pkgs.writeText "paths.nix" ''
        let
          mk = name: script: up: derivation {
            inherit name up;
            system = builtins.currentSystem;
            builder = "/bin/sh";
            args = [ "-c" script ];
          };
        in
        rec {
          upstream = mk "upstream" "echo upstream > $out" "";
          own = mk "own" "echo $up $out > $out" "''${upstream}";
          own2 = mk "own2" "echo own2 $up > $out" "''${upstream}";
        }
      '';
    in
    {
      checks = lib.optionalAttrs (system == "x86_64-linux") {
        nix-cache = pkgs.testers.runNixOSTest {
          name = "nix-cache";

          nodes.machine = {
            imports = [
              "${inputs.niks3}/nix/nixosModules/niks3.nix"
              (common.rustfsModule { })
            ];
            nix.settings = common.nixSettings;
            services.niks3 = {
              enable = true;
              package = pkgs.niks3;
              serverPackage = pkgs.niks3;
              inherit (common) s3 apiTokenFile;
              signKeyFiles = [ common.signing.secretKeyFile ];
              readProxy.enable = true;
            };
          };

          testScript = ''
            url = "http://127.0.0.1:5751"
            env = f"NIKS3_SERVER_URL={url} NIKS3_AUTH_TOKEN_FILE=${common.apiTokenFile}"

            machine.wait_for_unit("niks3.service")
            machine.wait_for_open_port(5751)


            def build(name):
                return machine.succeed(f"nix-build ${paths} -A {name} --no-out-link").strip()


            def narinfo(path):
                return f"{url}/{path.removeprefix('/nix/store/')[:32]}.narinfo"


            def status(path):
                return machine.succeed(
                    f"curl -so /dev/null -w '%{{http_code}}' {narinfo(path)}"
                )


            upstream, own, own2 = build("upstream"), build("own"), build("own2")
            machine.succeed(
                "nix key generate-secret --key-name cache.nixos.org-1 > /tmp/key",
                f"nix store sign -k /tmp/key {upstream}",
            )

            with subtest("only the unsigned path is uploaded"):
                machine.succeed(f"{env} ${patched} push {own}")
                assert status(own) == "200"
                assert status(upstream) == "404"

            with subtest("the narinfo keeps both references"):
                references = machine.succeed(f"curl -sf {narinfo(own)} | grep ^References:")
                for path in (upstream, own):
                    assert path.removeprefix("/nix/store/") in references, references

            with subtest("a pushed system can be pinned"):
                machine.succeed(f"{env} ${patched} push --pin rwzfs {own}")
                assert machine.succeed(f"{env} ${patched} pins list --names-only").strip() == "rwzfs"

            with subtest("pushing only upstream paths does nothing"):
                machine.succeed(f"{env} ${patched} push {upstream}")
                assert status(upstream) == "404"

            with subtest("garbage collection keeps the pin"):
                machine.succeed(f"{env} ${patched} gc --older-than 0s --force")
                assert status(own) == "200"

            with subtest("the stock client duplicates upstream"):
                machine.succeed(f"{env} ${stock} push {own2}")
                assert status(own2) == "200"
                assert status(upstream) == "200"
          '';
        };
      };
    };
}
