{
  config,
  ...
}:
{
  flake.modules.nixos."hosts/nixos/zylphia" = {
    imports =
      with config.flake.modules.nixos;
      with config.flake.nixosModules;
      [
        # Modules
        ai-agents
        base
        zylphia-disko
        zylphia-hardware
        intel-graphics
        power-saving
        security
        shell
        shell-host

        # Users
        hcentner

        # Apps
        password-manager

        # Services
        b2-metrics
        immich
        kopia-backup
        nix-cache-client
        nix-cache-server
        secrets
        syncthing
        tailscale
        paperless
        node-exporter
        perses
        victoriametrics

        ephemeral-root
      ]
      ++ [
        {
          home-manager.users.hcentner = {
            imports = with config.flake.modules.homeManager; [
              # Modules
              ai-agents
              base
              shell
              shell-host

              # Users
              hcentner

              # Languages
              haskell
              nix
              rust

              # Apps
              editor
              kopia-backup

              ephemeral-root
            ];
          };
        }
      ];
  };
}
