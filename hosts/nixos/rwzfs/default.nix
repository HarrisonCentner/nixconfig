{
  config,
  ...
}:
{
  flake.modules.nixos."hosts/nixos/rwzfs" = {
    imports =
      with config.flake.modules.nixos;
      with config.flake.nixosModules;
      [
        # Modules
        ai-agents
        base
        rwzfs-disko
        rwzfs-hardware
        rwzfs-syncthing
        desktop-niri
        intel-graphics
        security
        shell
        shell-host

        # Users
        hcentner

        # Apps
        browser
        library
        password-manager

        # Services
        cloud-media
        docker
        gnupg
        kopia-backup
        microvm-host
        music
        calendar
        nix-cache-client
        secrets
        syncthing
        tailscale
      ]
      ++ [
        {
          location.address = "New York";

          home-manager.users.hcentner = {
            imports = with config.flake.modules.homeManager; [
              # Modules
              ai-agents
              base
              desktop-niri
              noctalia-shell
              security
              shell
              shell-host

              # Users
              hcentner

              # Languages
              clojure
              dhall
              haskell
              nix
              rust

              # Apps
              airplay
              browser
              design
              editor
              everyday
              library
              messaging
              movies
              notes
              obs
              office
              password-manager
              photography
              tidal

              # Services
              cloud
              docker
              kopia-backup
              music
            ];
          };
        }
      ];
  };
}
