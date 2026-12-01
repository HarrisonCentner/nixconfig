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
        ++ ban "Exit with `System.Exit.die`, or return the failure as a value." [
          "Prelude.error"
          "Prelude.errorWithoutStackTrace"
        ]
        ++ ban "Prints a GHC backtrace under the message; use `System.Exit.die`." [
          "Turtle.die"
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
    {
      modules = [
        {
          name = "System.Process.**";
          within = [ ];
          message = "Run subprocesses through turtle (`Tu.proc`, `Tu.procStrictWithErr`).";
        }
        {
          name = "Turtle";
          as = "Tu";
          message = "Import turtle as `Tu`.";
        }
        {
          name = "Data.Text";
          as = "T";
          message = "Import `Data.Text` as `T`.";
        }
        {
          name = "Options.Applicative";
          as = "Opt";
          message = "Import optparse-applicative as `Opt`.";
        }
      ];
    }
  ];
in
{
  perSystem =
    { pkgs, ... }:
    let
      # hints are YAML upstream; JSON is a subset, so they stay in Nix.
      # hlint picks its parser from the extension.
      hintFile = pkgs.writeText "hlint.yaml" (builtins.toJSON hints);
    in
    {
      lint.hlintHints = hintFile;
      treefmt.settings.formatter.hlint.options = [ "--hint=${hintFile}" ];
    };
}
