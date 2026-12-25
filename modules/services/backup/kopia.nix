{ mkOpSecret, ... }:
let
  region = "us-east-005";
  endpoint = "s3.${region}.backblazeb2.com";
in
{
  flake.modules = {
    nixos.base =
      { lib, ... }:
      {
        options.backup = {
          directories = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          exclude = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        };
      };

    homeManager.base =
      { lib, ... }:
      {
        options.backup = {
          directories = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          exclude = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        };
      };

    nixos.kopia-backup =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.pathReport.backup) exclude;
        sources = config.pathReport.backup.directories;

        inherit (config.networking) hostName;
        secretPaths = config.services.onepassword-secrets.secretPaths;

        sourceIgnores =
          source: map (lib.removePrefix source) (lib.filter (lib.hasPrefix "${source}/") exclude);

        kopiaEnv = {
          KOPIA_CONFIG_PATH = "/var/lib/kopia/repository.config";
          KOPIA_CACHE_DIRECTORY = "/var/cache/kopia";
          KOPIA_LOG_DIR = "/var/log/kopia";
          HOME = "/var/lib/kopia";
        };
        common = {
          Type = "oneshot";
          User = "root";
        };
        # yield to interactive services; a runaway snapshot is killed, not swapped
        batch = {
          Nice = 19;
          IOSchedulingClass = "idle";
          CPUQuota = "100%";
          IOWeight = 20;
          MemoryHigh = "15%";
          MemoryMax = "25%";
          MemorySwapMax = "1G";
          Restart = "on-failure";
          RestartSec = "2min";
        };
        # ride out transient post-resume DNS/network races without looping forever
        retryUnit = {
          StartLimitIntervalSec = "15min";
          StartLimitBurst = 3;
        };
        kopiaExec =
          name: args:
          lib.getExe (
            pkgs.writeShellApplication {
              name = "kopia-${name}";
              text = ''
                KOPIA_PASSWORD="$(cat ${secretPaths.kopiaPassword})"
                export KOPIA_PASSWORD
                exec ${pkgs.kopia}/bin/kopia ${args}
              '';
            }
          );

        storageArgs = lib.escapeShellArgs [
          "--bucket=${hostName}-backup"
          "--endpoint=${endpoint}"
          "--region=${region}"
        ];
        # runs as ExecStopPost, so failed runs report too
        pushMetrics =
          operation:
          lib.getExe (
            pkgs.writeShellApplication {
              name = "kopia-${operation}-metrics";
              runtimeInputs = with pkgs; [
                curl
                jq
                systemd
                config.services.tailscale.package
              ];
              text = ''
                ${
                  if config.services.victoriametrics.enable then
                    ''
                      url=http://${config.services.victoriametrics.listenAddress}
                    ''
                  else
                    ''
                      url=https://victoriametrics.$(tailscale status --json | jq -er .MagicDNSSuffix)
                    ''
                }
                now=$(date +%s)
                started=$(systemctl show --timestamp=unix --property=ExecMainStartTimestamp --value kopia-${operation}.service)
                started=''${started#@}
                success=0
                [ "$SERVICE_RESULT" = success ] && success=1

                labels='{instance="${hostName}",operation="${operation}"}'
                {
                  echo "kopia_last_run_timestamp_seconds$labels $now"
                  echo "kopia_last_run_success$labels $success"
                  # empty when ExecStartPre failed
                  if [ -n "$started" ]; then
                    echo "kopia_last_run_duration_seconds$labels $((now - started))"
                  fi
                  if [ "$success" = 1 ]; then
                    echo "kopia_last_success_timestamp_seconds$labels $now"
                  fi
                } | curl --fail --silent --show-error --max-time 15 \
                  --retry 3 --retry-all-errors --retry-max-time 45 \
                  --data-binary @- "$url/api/v1/import/prometheus"
              '';
            }
          );
        initScript = lib.getExe (
          pkgs.writeShellApplication {
            name = "kopia-init";
            text = ''
              [ -e "$KOPIA_CONFIG_PATH" ] && exit 0

              KOPIA_PASSWORD="$(cat ${secretPaths.kopiaPassword})"
              AWS_ACCESS_KEY_ID="$(cat ${secretPaths.kopiaKeyId})"
              AWS_SECRET_ACCESS_KEY="$(cat ${secretPaths.kopiaAppKey})"
              export KOPIA_PASSWORD AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

              kopia=${pkgs.kopia}/bin/kopia
              # connect fails on an empty bucket, create fails on a populated one
              "$kopia" repository connect s3 ${storageArgs} \
                || "$kopia" repository create s3 ${storageArgs}
            '';
          }
        );
        backupScript = lib.getExe (
          pkgs.writeShellApplication {
            name = "kopia-backup";
            bashOptions = [
              "nounset"
              "pipefail"
            ];
            text = ''
              KOPIA_PASSWORD="$(cat ${secretPaths.kopiaPassword})"
              export KOPIA_PASSWORD

              # a source absent on this host must not fail the whole snapshot
              present=()
              for src in ${lib.escapeShellArgs sources}; do
                if [ -e "$src" ]; then
                  present+=("$src")
                else
                  echo "kopia-backup: skipping missing source $src"
                fi
              done

              exec ${pkgs.kopia}/bin/kopia snapshot create "''${present[@]}"
            '';
          }
        );
        # make kopia declarative by clearing policy before each run
        ignoreSteps = map (
          source:
          let
            ignores = sourceIgnores source;
          in
          lib.getExe (
            pkgs.writeShellApplication {
              name = "kopia-ignore-${baseNameOf source}";
              text = ''
                [ -e ${lib.escapeShellArg source} ] || exit 0
                KOPIA_PASSWORD="$(cat ${secretPaths.kopiaPassword})"
                export KOPIA_PASSWORD
                kopia=${pkgs.kopia}/bin/kopia
                "$kopia" policy set ${lib.escapeShellArg source} --clear-ignore
                ${lib.optionalString (ignores != [ ]) ''
                  "$kopia" policy set ${lib.escapeShellArg source} ${
                    lib.concatMapStringsSep " " (p: "--add-ignore ${lib.escapeShellArg p}") ignores
                  }
                ''}
              '';
            }
          )
        ) sources;
      in
      {
        services.onepassword-secrets.secrets =
          let
            mkKopiaSecret =
              field:
              mkOpSecret {
                service = "kopia-${hostName}";
                inherit field;
                owner = "root";
                services = [
                  "kopia-init"
                  "kopia-backup"
                  "kopia-maintenance"
                ];
              };
          in
          {
            kopiaPassword = mkKopiaSecret "password";
            kopiaKeyId = mkKopiaSecret "key_id";
            kopiaAppKey = mkKopiaSecret "app_key";
          };

        environment.systemPackages = [ pkgs.kopia ];

        ephemeralRoot.persist.directories = [
          "/var/lib/kopia"
        ];

        systemd = {
          tmpfiles.rules = [
            "d /var/lib/kopia 0700 root root -"
            "d /var/cache/kopia 0700 root root -"
            "d /var/log/kopia 0755 root root -"
          ];

          services = {
            kopia-init = {
              description = "Kopia repository connect";
              after = [ "network-online.target" ];
              wants = [ "network-online.target" ];
              environment = kopiaEnv;
              serviceConfig = lib.mkMerge [
                common
                {
                  RemainAfterExit = true;
                  ExecStart = initScript;
                }
              ];
            };

            kopia-backup = {
              description = "Kopia snapshot";
              after = [
                "network-online.target"
                "kopia-init.service"
              ];
              wants = [ "network-online.target" ];
              requires = [ "kopia-init.service" ];
              unitConfig = retryUnit;
              environment = kopiaEnv;
              serviceConfig = lib.mkMerge [
                common
                batch
                {
                  ExecStartPre = [
                    (kopiaExec "policy" "policy set --global --compression=zstd")
                  ]
                  ++ ignoreSteps;
                  ExecStart = backupScript;
                  ExecStopPost = "-${pushMetrics "backup"}";
                }
              ];
            };

            kopia-maintenance = {
              description = "Kopia repository maintenance (full)";
              after = [
                "network-online.target"
                "kopia-init.service"
              ];
              wants = [ "network-online.target" ];
              requires = [ "kopia-init.service" ];
              unitConfig = retryUnit;
              environment = kopiaEnv;
              serviceConfig = lib.mkMerge [
                common
                batch
                {
                  ExecStart = kopiaExec "maintenance" "maintenance run --full";
                  ExecStopPost = "-${pushMetrics "maintenance"}";
                }
              ];
            };
          };

          timers = {
            kopia-backup = {
              wantedBy = [ "timers.target" ];
              timerConfig = {
                # clear of immich's midnight nightly tasks
                OnCalendar = "*-*-* 04:00:00";
                Persistent = true;
                RandomizedDelaySec = "1h";
              };
            };

            kopia-maintenance = {
              wantedBy = [ "timers.target" ];
              timerConfig = {
                OnCalendar = "weekly";
                Persistent = true;
                RandomizedDelaySec = "2h";
              };
            };
          };
        };
      };

    homeManager.kopia-backup =
      {
        pkgs,
        ...
      }:
      {
        home.packages = [
          pkgs.backblaze-b2
        ];
      };
  };
}
