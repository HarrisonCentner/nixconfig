{ config, lib, ... }:
let
  port = 8080;
  project = "homelab";
  datasource = "victoriametrics";

  query = expr: legend: {
    kind = "TimeSeriesQuery";
    spec.plugin = {
      kind = "PrometheusTimeSeriesQuery";
      spec = lib.mergeAttrsList [
        {
          datasource = {
            kind = "PrometheusDatasource";
            name = datasource;
          };
          query = expr;
        }
        (lib.optionalAttrs (legend != null) { seriesNameFormat = legend; })
      ];
    };
  };

  persesLib = {
    ref = name: { "$ref" = "#/spec/panels/${name}"; };

    dashboard =
      {
        name,
        title,
        duration,
        panels,
        layouts,
      }:
      {
        kind = "Dashboard";
        metadata = {
          inherit name project;
        };
        spec = {
          display.name = title;
          inherit duration panels layouts;
        };
      };

    statPanel =
      {
        name,
        expr,
        legend ? null,
        unit ? "decimal",
        thresholds ? null,
        mappings ? null,
      }:
      {
        kind = "Panel";
        spec = {
          display.name = name;
          plugin = {
            kind = "StatChart";
            spec = lib.mergeAttrsList [
              {
                calculation = "last-number";
                format.unit = unit;
              }
              (lib.optionalAttrs (thresholds != null) { inherit thresholds; })
              (lib.optionalAttrs (mappings != null) { inherit mappings; })
            ];
          };
          queries = [ (query expr legend) ];
        };
      };

    timeSeriesPanel =
      {
        name,
        expr,
        legend ? null,
        unit ? "decimal",
      }:
      {
        kind = "Panel";
        spec = {
          display.name = name;
          plugin = {
            kind = "TimeSeriesChart";
            spec = {
              legend.position = "bottom";
              yAxis.format.unit = unit;
            };
          };
          queries = [ (query expr legend) ];
        };
      };
  };

  mkProvisioningDir =
    pkgs: vmUrl:
    let
      yaml = pkgs.formats.yaml { };
      baseFiles = {
        "01-project.yaml" = {
          kind = "Project";
          metadata.name = project;
        };
        "02-datasource.yaml" = {
          kind = "Datasource";
          metadata = {
            name = datasource;
            inherit project;
          };
          spec = {
            default = true;
            plugin = {
              kind = "PrometheusDatasource";
              spec.proxy = {
                kind = "HTTPProxy";
                spec.url = vmUrl;
              };
            };
          };
        };
      };
      dashboardFiles = lib.mapAttrs' (
        name: value: lib.nameValuePair "10-dashboard-${name}.yaml" value
      ) config.perses.dashboards;
      files = lib.mergeAttrsList [
        baseFiles
        dashboardFiles
      ];
    in
    pkgs.linkFarm "perses-provisioning" (
      builtins.mapAttrs (name: value: yaml.generate name value) files
    );
in
{
  options.perses.dashboards = lib.mkOption {
    type = lib.types.attrsOf lib.types.attrs;
    default = { };
  };

  config = {
    _module.args = {
      inherit persesLib;
    };

    perSystem =
      { pkgs, ... }:
      let
        provisioning = mkProvisioningDir pkgs "http://127.0.0.1:8428/";
      in
      {
        checks.perses-provisioning =
          pkgs.runCommand "perses-provisioning-check"
            {
              nativeBuildInputs = [ pkgs.perses ];
            }
            ''
              mkdir -p plugins
              for f in ${pkgs.perses.pluginsArchive}/*.tar.gz; do
                d="plugins/$(basename "$f" .tar.gz)"
                mkdir -p "$d"
                tar -xzf "$f" -C "$d"
              done
              percli lint --plugin.path plugins -d ${provisioning}
              touch $out
            '';
      };

    flake.modules.nixos.perses =
      {
        config,
        pkgs,
        ...
      }:
      let
        vmUrl = "http://${config.services.victoriametrics.listenAddress}/";
      in
      {
        services.perses = {
          enable = true;
          listenAddress = "127.0.0.1";
          inherit port;
          settings = {
            # allow proxying to the local VictoriaMetrics instance on loopback
            datasource.proxy.allowed_networks = [ "127.0.0.1/32" ];
            provisioning.folders = [ (mkProvisioningDir pkgs vmUrl) ];
          };
        };

        # static user: DynamicUser's /var/lib/private doesn't survive impermanence binds
        systemd.services.perses = {
          after = [ "victoriametrics.service" ];
          serviceConfig = {
            DynamicUser = lib.mkForce false;
            User = "perses";
            Group = "perses";
            CPUQuota = "50%";
            MemoryHigh = "256M";
            MemoryMax = "512M";
          };
        };
        users = {
          users.perses = {
            isSystemUser = true;
            group = "perses";
          };
          groups.perses = { };
        };

        tailscaleServices.perses = port;

        ephemeralRoot.persist.directories = [ "/var/lib/perses" ];
      };
  };
}
