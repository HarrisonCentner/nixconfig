{ lib, rootPath, ... }:
let
  lock = builtins.fromJSON (builtins.readFile (rootPath + "/flake.lock"));

  # noctalia: its cachix substitutes; ghc-wasm-meta: toolchain shared with boybox
  ownNixpkgs = [
    "ghc-wasm-meta"
    "noctalia"
  ];

  strays = lib.attrNames (
    lib.filterAttrs (
      name: node:
      !(lib.elem name ownNixpkgs)
      && builtins.isString node
      && builtins.isString (lock.nodes.${node}.inputs.nixpkgs or [ ])
    ) lock.nodes.root.inputs
  );
in
{
  perSystem =
    { pkgs, ... }:
    {
      checks.inputs-follow-nixpkgs =
        assert lib.assertMsg (
          strays == [ ]
        ) "inputs that bring their own nixpkgs instead of following ours: ${toString strays}";
        pkgs.runCommand "inputs-follow-nixpkgs" { } "touch $out";
    };
}
