{
  flake.modules.nixos.invidious = _: {
    services.invidious = {
      enable = true;
    };
  };
}
