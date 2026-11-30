{
  flake.modules.nixos.intel-graphics =
    {
      pkgs,
      lib,
      config,
      ...
    }:
    {
      hardware = {
        enableRedistributableFirmware = true;
        firmware = [ pkgs.linux-firmware ];
        cpu.intel.updateMicrocode = lib.mkDefault config.hardware.enableRedistributableFirmware;
        graphics = {
          enable = true;
          extraPackages = [
            pkgs.intel-media-driver
          ];
        };
      };
    };
}
