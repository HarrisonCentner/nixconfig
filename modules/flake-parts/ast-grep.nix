{ inputs, lib, ... }:
let
  identifier = "^[A-Za-z_][A-Za-z0-9_'-]*$";

  nixInstallUrl = "https://releases.nixos.org/nix/nix-${inputs.nixpkgs.legacyPackages.x86_64-linux.nix.version}/install";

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

  requireExtension = extension: {
    language = "haskell";
    message = "Add `{-# LANGUAGE ${extension} #-}`; every Haskell program enables it.";
    rule = {
      kind = "header";
      not.inside = {
        kind = "haskell";
        stopBy = "end";
        has = {
          kind = "pragma";
          regex = "LANGUAGE[^#]*\\b${extension}\\b";
          stopBy = "end";
        };
      };
    };
  };

  rules = {
    haskell-strict-data = requireExtension "StrictData";
    haskell-import-qualified-post = requireExtension "ImportQualifiedPost";

    haskell-postpositive-qualified = {
      language = "haskell";
      message = "Write `import M qualified as X`, not `import qualified M as X`.";
      rule = {
        kind = "import";
        regex = "^import\\s+qualified\\b";
      };
    };

    haskell-export-main = {
      language = "haskell";
      message = "Write `module Main (main) where`; with only `main` exported, GHC rejects dead code.";
      rule = {
        kind = "header";
        not.regex = "^module\\s+Main\\s*\\(\\s*main\\s*\\)\\s*where";
      };
      # shared by the wasm program and its native tests
      ignores = [ "**/nix-cache/worker/Core.hs" ];
    };

    haskell-no-shebang = {
      language = "haskell";
      message = "Drop the shebang; scripts are compiled through `haskellScripts`, never run with runghc.";
      rule = {
        kind = "cpp";
        regex = "^#!";
      };
    };

    haskell-parse-args = {
      language = "haskell";
      message = "Parse arguments with optparse-applicative (`Opt.execParser`), not `getArgs`.";
      rule = {
        kind = "variable";
        regex = "^getArgs$";
      };
      ignores = [ "**/modules/shell/ai/agent-jail.hs" ];
    };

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

    vm-tests-are-checks = {
      message = "Bind the VM test under `checks`; other outputs are skipped by `nix flake check` and `verify`.";
      rule = {
        kind = "identifier";
        regex = "^(runNixOSTest|nixosTest)$";
        not.inside = {
          kind = "binding";
          stopBy = "end";
          has = {
            field = "attrpath";
            regex = "^checks(\\.|$)";
          };
        };
      };
    };

    ci-nix-matches-flake = {
      language = "yaml";
      message = "Add `with: { install_url: ${nixInstallUrl} }` so CI runs the Nix that flake.lock pins.";
      rule = {
        kind = "block_mapping";
        has = {
          kind = "block_mapping_pair";
          regex = "^uses:\\s*cachix/install-nix-action@";
        };
        not.has = {
          kind = "block_mapping_pair";
          regex = "^with:[\\s\\S]*install_url:\\s*${lib.escapeRegex nixInstallUrl}(\\s|$)";
        };
      };
    };

    actions-pinned-to-sha = {
      language = "yaml";
      message = "Pin the action to a full commit SHA and keep the version in a trailing comment.";
      rule = {
        kind = "block_mapping_pair";
        regex = "^uses:\\s*";
        not.regex = "^uses:\\s*(\\.\\/|[^\\s@]+@[0-9a-f]{40}(\\s|$))";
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
      lint.astGrepRules = ruleFiles;

      checks.ast-grep = pkgs.runCommand "ast-grep-check" { nativeBuildInputs = [ pkgs.ast-grep ]; } ''
        ${lib.concatMapStringsSep "\n" (
          file: "ast-grep scan --rule ${file} ${inputs.self} ${inputs.self}/.github"
        ) ruleFiles}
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
