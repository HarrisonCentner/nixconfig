{ lib, wrapHaskellScript, ... }:
{
  haskellScripts.lint-annotate = {
    src = ./lint-annotate.hs;
    libraries =
      hp: with hp; [
        aeson
        github-workflow-commands
        lens
        text
        turtle
      ];
  };

  perSystem =
    { config, pkgs, ... }:
    {
      options.lint = {
        astGrepRules = lib.mkOption { type = lib.types.listOf lib.types.package; };
        hlintHints = lib.mkOption { type = lib.types.package; };
      };

      config.apps.lint-annotate = {
        type = "app";
        program = lib.getExe (
          wrapHaskellScript pkgs "lint-annotate" {
            env = {
              AST_GREP_RULES = lib.concatStringsSep ":" config.lint.astGrepRules;
              HLINT_HINTS = "${config.lint.hlintHints}";
            };
            path = with pkgs; [
              ast-grep
              git
              hlint
              statix
            ];
          }
        );
      };
    };
}
