{
  haskellScripts.verify = {
    src = ./verify.hs;
    libraries =
      hp: with hp; [
        aeson
        async
        bytestring
        containers
        filepath
        process
      ];
  };
}
