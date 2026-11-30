{
  haskellScripts.closure-diff = {
    src = ./closure-diff.hs;
    libraries =
      hp: with hp; [
        aeson
        bytestring
        directory
        filepath
        github-workflow-commands
        lens
        process
        text
      ];
  };
}
