{ lib, config, ... }:
let
  compile =
    pkgs: name:
    let
      spec = config.haskellScripts.${name};
    in
    pkgs.writers.writeHaskellBin name {
      ghcArgs = [
        "-Wall"
        "-Werror"
        "-Wmissing-import-lists"
      ];
      libraries = lib.unique (
        lib.optional spec.completions pkgs.haskellPackages.optparse-applicative
        ++ spec.libraries pkgs.haskellPackages
      );
    } (builtins.readFile spec.src);

  wrap =
    pkgs: name:
    {
      env ? { },
      path ? [ ],
    }:
    unwrapped:
    let
      flags =
        lib.mapAttrsToList (n: v: "--set ${n} ${lib.escapeShellArg v}") env
        ++ lib.optional (path != [ ]) "--prefix PATH : ${lib.makeBinPath path}";

      wrapped =
        if flags == [ ] then
          unwrapped
        else
          pkgs.runCommand name
            {
              nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
              meta.mainProgram = name;
            }
            ''
              makeWrapper ${unwrapped}/bin/${name} $out/bin/${name} ${lib.concatStringsSep " " flags}
            '';

      completionFiles = {
        bash = "bash-completion/completions/${name}";
        zsh = "zsh/site-functions/_${name}";
        fish = "fish/vendor_completions.d/${name}.fish";
      };
    in
    pkgs.symlinkJoin {
      inherit name;
      paths = [ wrapped ];
      meta.mainProgram = name;
      # every wrapped binary parses with optparse-applicative, which answers
      # --*-completion-script before main runs
      postBuild = lib.concatStrings (
        lib.mapAttrsToList (shell: file: ''
          mkdir -p $out/share/${dirOf file}
          ${wrapped}/bin/${name} --${shell}-completion-script ${name} > $out/share/${file}
        '') completionFiles
      );
    };
in
{
  options.haskellScripts = lib.mkOption {
    default = { };
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
          src = lib.mkOption { type = lib.types.path; };
          libraries = lib.mkOption {
            # GHC boot libraries are null in haskellPackages
            type = lib.types.functionTo (lib.types.listOf (lib.types.nullOr lib.types.package));
            default = _: [ ];
          };
          completions = lib.mkOption {
            type = lib.types.bool;
            default = true;
          };
        };
      }
    );
  };

  config = {
    _module.args = {
      haskellScript = compile;

      wrapHaskellScript =
        pkgs: name: opts:
        wrap pkgs name opts (compile pkgs name);

      # callers outside this repo still pass the source inline
      writeHaskellBinWrapped =
        pkgs: name:
        {
          env ? { },
          path ? [ ],
          libraries ? [ ],
          ...
        }@opts:
        source:
        wrap pkgs name { inherit env path; } (
          pkgs.writers.writeHaskellBin name (lib.mergeAttrsList [
            (builtins.removeAttrs opts [
              "env"
              "path"
              "libraries"
            ])
            { libraries = lib.unique ([ pkgs.haskellPackages.optparse-applicative ] ++ libraries); }
          ]) source
        );
    };

    perSystem =
      { pkgs, ... }:
      {
        packages = lib.mapAttrs (name: _: compile pkgs name) config.haskellScripts;
      };
  };
}
