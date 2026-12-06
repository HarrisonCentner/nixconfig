{
  flake.modules.homeManager.obs = {
    programs.obs-studio.enable = true;

    ephemeralRoot.persist.directories = [
      ".config/obs-studio"
    ];
    backup.directories = [
      ".config/obs-studio"
    ];
  };
}
