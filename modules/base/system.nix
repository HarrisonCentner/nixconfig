{
  flake.modules = {
    nixos.base =
      { pkgs, ... }:
      {
        system = {
          stateVersion = "25.11";
          switch.enable = true;
        };
        environment.systemPackages = [ pkgs.pciutils ];
      };
    darwin.base.system.stateVersion = 5;
    homeManager.base.home.stateVersion = "24.11";
  };
}
