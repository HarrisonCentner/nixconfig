{ persesLib, ... }:
let
  inherit (persesLib) dashboard ref timeSeriesPanel;
in
{
  perses.dashboards.node = dashboard {
    name = "node";
    title = "Node Health";
    duration = "24h";
    panels = {
      cpu = timeSeriesPanel {
        name = "CPU Usage";
        expr = ''100 - (avg by (instance) (rate(node_cpu_seconds_total{mode="idle"}[5m])) * 100)'';
        legend = "{{instance}}";
        unit = "percent";
      };
      memory = timeSeriesPanel {
        name = "Memory Usage";
        expr = "(1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100";
        legend = "{{instance}}";
        unit = "percent";
      };
      disk = timeSeriesPanel {
        name = "Disk Usage";
        expr = ''(1 - node_filesystem_avail_bytes{mountpoint=~"/|/persist"} / node_filesystem_size_bytes{mountpoint=~"/|/persist"}) * 100'';
        legend = "{{instance}} {{mountpoint}}";
        unit = "percent";
      };
      power = timeSeriesPanel {
        name = "Package Power (Watts)";
        expr = "sum by (instance) (rate(node_rapl_package_joules_total[5m]))";
        legend = "{{instance}}";
      };
    };
    layouts = [
      {
        kind = "Grid";
        spec = {
          display.title = "System";
          items = [
            {
              x = 0;
              y = 0;
              width = 12;
              height = 8;
              content = ref "cpu";
            }
            {
              x = 12;
              y = 0;
              width = 12;
              height = 8;
              content = ref "memory";
            }
            {
              x = 0;
              y = 8;
              width = 12;
              height = 8;
              content = ref "disk";
            }
            {
              x = 12;
              y = 8;
              width = 12;
              height = 8;
              content = ref "power";
            }
          ];
        };
      }
    ];
  };
}
