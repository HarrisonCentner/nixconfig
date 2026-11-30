{ opnixSecretsDir, wrapHaskellScript, ... }:
{
  haskellScripts.opnix-restore = {
    src = ./opnix-restore.hs;
    libraries =
      hp: with hp; [
        aeson
        directory
        text
        turtle
      ];
  };

  flake.modules.nixos.secrets =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      manifest = pkgs.writeText "opnix-restore-manifest.json" (
        builtins.toJSON (
          lib.mapAttrsToList (name: secret: {
            inherit name;
            path = config.services.onepassword-secrets.secretPaths.${name};
            inherit (secret)
              reference
              owner
              group
              mode
              services
              ;
          }) config.services.onepassword-secrets.secrets
        )
      );

      restartSeconds = 30;
      startLimitBurst = 4;
      startLimitIntervalSeconds = 600;

      opnix-restore = wrapHaskellScript pkgs "opnix-restore" {
        env.OPNIX_RESTORE_MANIFEST = manifest;
        path = [ pkgs._1password-cli ];
      };
    in
    {
      services.onepassword-secrets = {
        enable = true;
        tokenFile = "/var/lib/opnix/token";
        outputDir = opnixSecretsDir;
      };

      assertions = [
        {
          assertion = startLimitIntervalSeconds > startLimitBurst * restartSeconds;
          message = "opnix-secrets: the start limit window must outlast its burst of restarts, or the limit never trips";
        }
      ];

      systemd.services.opnix-secrets = {
        serviceConfig.RestartSec = lib.mkForce restartSeconds;
        unitConfig = {
          StartLimitIntervalSec = lib.mkForce startLimitIntervalSeconds;
          StartLimitBurst = lib.mkForce startLimitBurst;
        };
      };

      environment.systemPackages = [ opnix-restore ];

      ephemeralRoot.persist.directories = [ "/var/lib/opnix" ];
    };
}
