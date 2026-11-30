{ inputs, lib, ... }:
let
  identifier = "^[A-Za-z_][A-Za-z0-9_'-]*$";

  # a pattern cannot compare namespaces of arbitrary depth, so each rule
  # fixes the shape of one
  withListItems = namespace: {
    message = "Use `with <ns>; [ a b ]` instead of qualifying list items (`[ ns.a ns.b ]`).";
    rule.pattern = "[$$$A ${namespace}.$X $$$B ${namespace}.$Y $$$C]";
    constraints = {
      X.regex = identifier;
      Y.regex = identifier;
    };
  };

  rules = {
    with-list-items = withListItems "$NS";
    with-list-items-pkgs = withListItems "pkgs.$SET";
    with-list-items-modules = withListItems "config.flake.modules.$CLASS";

    with-only-on-lists = {
      message = "`with` is only for lists; use `inherit (ns) a b;` or qualify the names.";
      rule = {
        kind = "with_expression";
        not.has = {
          field = "body";
          any = [
            { kind = "list_expression"; }
            { kind = "with_expression"; }
            {
              kind = "binary_expression";
              has.kind = "list_expression";
            }
          ];
        };
      };
    };

    no-attrset-update = {
      message = "Use `lib.mkMerge [ a b ]` for module values, or `lib.mergeAttrsList [ a b ]` for plain attrsets, instead of `a // b`.";
      rule.pattern = "$A // $B";
    };

    no-rec = {
      message = "Use `let` or `finalAttrs` instead of `rec { }`.";
      rule.kind = "rec_attrset_expression";
    };

    no-shell-scripts = {
      message = "Use `pkgs.writeShellApplication` (strict mode and shellcheck), or a Haskell script for anything non-trivial.";
      rule = {
        kind = "identifier";
        regex = "^write(Shell|Bash|Dash)?Script(Bin)?$|^write(Bash|Dash)(Bin)?$";
      };
    };

    haskell-through-registry = {
      message = "Register the script under `haskellScripts` so it is exposed as a package.";
      rule = {
        kind = "identifier";
        regex = "^writeHaskellBin$";
      };
      ignores = [
        "**/modules/lib/haskell.nix"
        "**/tests/shell/package.nix"
      ];
    };

    no-builtin-fetchers = {
      message = "Fetch through a flake input or a hashed `pkgs.fetch*`.";
      rule.any = [
        {
          kind = "identifier";
          regex = "^fetch(Tarball|Git|Tree|Mercurial)$";
        }
        { pattern = "builtins.fetchurl"; }
      ];
    };

    no-lookup-paths = {
      message = "`<...>` paths depend on NIX_PATH; use a flake input.";
      rule.kind = "spath_expression";
    };

    no-new-function = {
      language = "javascript";
      message = "`new Function` evaluates a string as code.";
      rule.any = [
        { pattern = "new Function($$$ARGS)"; }
        { pattern = "Function($$$ARGS)"; }
      ];
    };

    no-insecure-packages = {
      message = "Drop the insecure dependency instead of permitting it.";
      rule = {
        kind = "identifier";
        regex = "^(permittedInsecurePackages|allowInsecurePredicate)$";
      };
    };
  };
in
{
  perSystem =
    { pkgs, ... }:
    let
      # rules are YAML upstream; JSON is a subset, so they stay in Nix
      ruleFiles = lib.mapAttrsToList (
        id: rule:
        pkgs.writeText "${id}.json" (
          builtins.toJSON (
            lib.mergeAttrsList [
              {
                inherit id;
                language = "nix";
                severity = "error";
              }
              rule
            ]
          )
        )
      ) rules;
    in
    {
      checks.ast-grep = pkgs.runCommand "ast-grep-check" { nativeBuildInputs = [ pkgs.ast-grep ]; } ''
        ${lib.concatMapStringsSep "\n" (file: "ast-grep scan --rule ${file} ${inputs.self}") ruleFiles}
        touch $out
      '';

      checks.module-layout = pkgs.runCommand "module-layout-check" { } ''
        lone=$(find ${inputs.self}/modules ${inputs.self}/hosts ${inputs.self}/tests -name default.nix |
          while read -r file; do
            [ "$(ls -A "$(dirname "$file")" | wc -l)" = 1 ] && echo "$file"
          done || true)
        if [ -n "$lone" ]; then
          echo "single-file modules must be module.nix, not module/default.nix:"
          echo "$lone"
          exit 1
        fi
        touch $out
      '';
    };
}
