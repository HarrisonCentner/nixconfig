{
  haskellScripts.verify = {
    src = ./verify.hs;
    libraries =
      hp: with hp; [
        aeson
        async
        containers
        text
        turtle
      ];
  };
}
