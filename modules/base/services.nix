{
  flake.modules.nixos.base = {
    services = {
      journald.settings.Journal = {
        SystemMaxUse = "100M";
        MaxFileSec = "3day";
      };
    };
  };
}
