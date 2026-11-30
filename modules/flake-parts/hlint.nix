let
  ban =
    message: names:
    map (name: {
      inherit name message;
      within = [ ];
    }) names;

  hints = [
    {
      functions =
        ban "Partial; pattern match or use a total alternative." [
          "head"
          "tail"
          "fromJust"
          "read"
          "!!"
        ]
        ++ ban "Not allowed in scripts." [
          "undefined"
          "unsafePerformIO"
        ]
        ++ ban "Runs through a shell; pass the program and an argument list instead." [
          "system"
          "callCommand"
          "spawnCommand"
          "shell"
          "shells"
          "inshell"
          "inshellWithErr"
          "shellStrict"
          "shellStrictWithErr"
        ];
    }
  ];
in
{
  perSystem =
    { pkgs, ... }:
    {
      # hints are YAML upstream; JSON is a subset, so they stay in Nix.
      # hlint picks its parser from the extension.
      treefmt.settings.formatter.hlint.options = [
        "--hint=${pkgs.writeText "hlint.yaml" (builtins.toJSON hints)}"
      ];
    };
}
