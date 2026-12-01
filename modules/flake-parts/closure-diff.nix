{
  haskellScripts.closure-diff = {
    src = ./closure-diff.hs;
    libraries =
      hp: with hp; [
        aeson
        github-workflow-commands
        lens
        text
        turtle
      ];
  };
}
