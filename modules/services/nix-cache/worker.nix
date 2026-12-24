{ inputs, ... }:
{
  perSystem =
    {
      pkgs,
      lib,
      system,
      ...
    }:
    let
      ghcWasm = inputs.ghc-wasm-meta.packages.${system}.all_9_12;
      sha256 = pkgs.haskellPackages.cryptohash-sha256.src;

      wranglerConfig = pkgs.writeText "wrangler.json" (
        builtins.toJSON {
          name = "nix-cache";
          main = "worker.js";
          compatibility_date = "2026-11-30";
          workers_dev = false;
          routes = [
            {
              pattern = "cache.hcentner.dev";
              custom_domain = true;
            }
          ];
          rules = [
            {
              type = "ESModule";
              globs = [ "**/*.js" ];
            }
          ];
          observability.enabled = true;
          vars = {
            B2_ENDPOINT = "s3.us-east-005.backblazeb2.com";
            B2_REGION = "us-east-005";
            B2_BUCKET = "hcentner-nix-cache";
          };
        }
      );

      core =
        pkgs.runCommand "nix-cache-worker-core"
          {
            nativeBuildInputs = [ ghcWasm ];
          }
          ''
            export HOME=$TMPDIR
            mkdir sha objects $out
            tar xzf ${sha256} --strip-components=1 -C sha
            ghc() {
              wasm32-wasi-ghc -O2 -isha/src -Isha/cbits -outputdir objects "$@"
            }
            ghc -c sha/src/Compat.hs sha/src/Crypto/Hash/SHA256/FFI.hs sha/src/Crypto/Hash/SHA256.hs
            ghc -Wall -Werror -i${./worker} ${./worker/Main.hs} -o core.wasm -no-hs-main \
              -optl-mexec-model=reactor \
              -optl-Wl,--export=hs_init,--export=decide,--export=respond
            "$(wasm32-wasi-ghc --print-libdir)/post-link.mjs" -i core.wasm -o $out/core_jsffi.js
            wasm-opt -Oz core.wasm -o $out/core.wasm
          '';

      worker = pkgs.runCommand "nix-cache-worker" { } ''
        mkdir $out
        cp ${core}/* ${./worker}/*.js $out
        cp ${wranglerConfig} $out/wrangler.json
      '';
    in
    {
      packages.nix-cache-worker = worker;

      checks.nix-cache-worker =
        pkgs.runCommand "nix-cache-worker-check"
          {
            LANG = "C.UTF-8";
            nativeBuildInputs = [
              (pkgs.haskellPackages.ghcWithPackages (
                hp: with hp; [
                  base64-bytestring
                  cryptohash-sha256
                  hedgehog
                  tasty
                  tasty-hedgehog
                ]
              ))
            ];
          }
          ''
            cp ${./worker}/{Core,Test}.hs .
            ghc -Wall -Werror Test.hs -o worker-test
            ./worker-test
            touch $out
          '';

      apps = {
        deploy-cache-worker = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "deploy-cache-worker";
              runtimeInputs = [ pkgs.wrangler ];
              text = ''
                dir=$(mktemp -d)
                trap 'rm -rf "$dir"' EXIT
                cp ${worker}/* "$dir"
                chmod -R u+w "$dir"
                cd "$dir"
                wrangler deploy --no-bundle "$@"
              '';
            }
          );
        };

        rotate-cache-ro-key = {
          type = "app";
          program = lib.getExe (
            pkgs.writeShellApplication {
              name = "rotate-cache-ro-key";
              runtimeInputs = with pkgs; [
                backblaze-b2
                gawk
                wrangler
              ];
              text = ''
                old=$(backblaze-b2 key list | awk '$2 == "nix-cache-ro" { print $1 }')
                if [ -n "$old" ]; then
                  backblaze-b2 key delete "$old"
                fi
                out=$(backblaze-b2 key create --bucket hcentner-nix-cache nix-cache-ro listBuckets,listFiles,readFiles)
                awk '{printf "%s", $1}' <<< "$out" | wrangler secret put B2_KEY_ID --name nix-cache
                awk '{printf "%s", $2}' <<< "$out" | wrangler secret put B2_APP_KEY --name nix-cache
              '';
            }
          );
        };
      };
    };
}
