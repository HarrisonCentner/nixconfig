{
  flake.modules.nixos.firewall = _: {
    networking.firewall.enable = true;
  };
}
