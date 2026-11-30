{ inputs, ... }:
{
  imports = [ inputs.treefmt-nix.flakeModule ];

  perSystem =
    { pkgs, ... }:
    {
      # statix fix cannot repair every lint, so treefmt alone lets them pass
      checks.statix = pkgs.runCommand "statix-check" {
        nativeBuildInputs = [ pkgs.statix ];
      } "statix check ${inputs.self} && touch $out";

      treefmt = {
        projectRootFile = "flake.nix";
        programs = {
          deadnix = {
            enable = true;
            priority = 0;
          };
          statix = {
            enable = true;
            priority = 1;
          };
          nixfmt = {
            enable = true;
            priority = 2;
          };
          fourmolu.enable = true;
          hlint.enable = true;
          biome = {
            enable = true;
            settings = {
              formatter = {
                indentStyle = "space";
                indentWidth = 2;
              };
              linter.rules = {
                style.useConst = "error";
                suspicious = {
                  noVar = "error";
                  noDoubleEquals = "error";
                };
                correctness = {
                  noUnusedVariables = "error";
                  noUnusedImports = "error";
                };
                security.noGlobalEval = "error";
              };
              # injected into other apps, so only failures may reach their console
              overrides = [
                {
                  includes = [ "**/electron-vimium/shim.js" ];
                  linter.rules.suspicious.noConsole = {
                    level = "error";
                    options.allow = [ "error" ];
                  };
                }
              ];
            };
          };
        };
      };
    };
}
