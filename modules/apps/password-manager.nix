{ blockOutFromScreencast, ... }:
{
  flake.modules.nixos.password-manager = _: {
    nixpkgs.config.allowUnfree = true;
    programs = {
      _1password-gui.enable = true;
      _1password.enable = true;
    };

    ephemeralRoot.persist.directories = [
      "/etc/1password"
    ];
  };

  flake.modules.homeManager.password-manager = _: {
    wayland.windowManager.niri.settings._children = blockOutFromScreencast [
      "^com\\.onepassword\\.OnePassword$"
    ];

    ephemeralRoot.persist.directories = [
      ".config/1Password"
    ];
  };
}
