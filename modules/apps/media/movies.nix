{
  renameDesktopEntryNamed,
  ...
}:
{
  flake.modules.homeManager.movies = { pkgs, ... }: {
    home.packages = [
      pkgs.mpv
      (renameDesktopEntryNamed pkgs pkgs.mpv "mpv" "mpv")
    ];
  };
}
