{
  haskellScript,
  mkOpSecret,
  wrapHaskellScript,
  ...
}:
let
  name = "b2-metrics";
  logBucket = "hcentner-b2-logs";
  buckets = [
    "harrison-media-library"
    "rwzfs-backup"
    "zylphia-backup"
    logBucket
  ];
in
{
  haskellScripts.${name} = {
    src = ./b2-metrics.hs;
    libraries =
      hp: with hp; [
        aeson
        bytestring
        containers
        directory
        filepath
        text
        time
        turtle
      ];
  };

  perSystem =
    { pkgs, ... }:
    {
      checks.b2-metrics =
        pkgs.runCommand "b2-metrics-check"
          {
            nativeBuildInputs = [
              (haskellScript pkgs name)
              pkgs.rclone
              (pkgs.writeShellApplication {
                name = "curl";
                text = "cat > pushed";
              })
            ];
          }
          ''
            bash ${./b2-metrics-test.sh}
            touch $out
          '';
    };

  flake.modules.nixos.b2-metrics =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      stateDir = "/var/lib/${name}";
      secretPaths = config.services.onepassword-secrets.secretPaths;
      mkSecret =
        field:
        mkOpSecret {
          service = name;
          inherit field;
        };
    in
    {
      services.onepassword-secrets.secrets = {
        b2MetricsKeyId = mkSecret "key_id";
        b2MetricsAppKey = mkSecret "app_key";
      };

      users = {
        users.${name} = {
          isSystemUser = true;
          group = name;
        };
        groups.${name} = { };
      };

      systemd = {
        services.${name} = {
          description = "Push Backblaze B2 metrics to VictoriaMetrics";
          after = [
            "network-online.target"
            "opnix-secrets.service"
            "victoriametrics.service"
          ];
          wants = [ "network-online.target" ];
          serviceConfig = {
            Type = "oneshot";
            User = name;
            Group = name;
            StateDirectory = name;
            PrivateTmp = true;
            CPUQuota = "50%";
            MemoryMax = "512M";
            ExecStart = lib.getExe (
              wrapHaskellScript pkgs name {
                env = {
                  B2_METRICS_KEY_ID_FILE = secretPaths.b2MetricsKeyId;
                  B2_METRICS_APP_KEY_FILE = secretPaths.b2MetricsAppKey;
                  B2_METRICS_LOG_BUCKET = logBucket;
                  B2_METRICS_BUCKETS = lib.concatStringsSep " " buckets;
                  B2_METRICS_STATE_FILE = "${stateDir}/state.json";
                  B2_METRICS_IMPORT_URL = "http://${config.services.victoriametrics.listenAddress}/api/v1/import/prometheus";
                  RCLONE_CONFIG_B2_TYPE = "b2";
                };
                path = with pkgs; [
                  curl
                  rclone
                ];
              }
            );
          };
        };
        timers.${name} = {
          wantedBy = [ "timers.target" ];
          timerConfig = {
            OnCalendar = "00/6:30";
            Persistent = true;
            RandomizedDelaySec = "15m";
          };
        };
      };

      ephemeralRoot.persist.directories = [ stateDir ];
    };
}
