{ persesLib, ... }:
let
  inherit (persesLib)
    dashboard
    ref
    statPanel
    timeSeriesPanel
    ;
in
{
  perses.dashboards.backups = dashboard {
    name = "backups";
    title = "Backups & B2";
    duration = "7d";
    panels = {
      kopiaSuccess = statPanel {
        name = "Kopia Last Run Status";
        expr = "last_over_time(kopia_last_run_success[48h])";
        legend = "{{instance}} ({{operation}})";
        thresholds = {
          defaultColor = "#e02f44";
          steps = [
            {
              value = 1;
              color = "#299c46";
            }
          ];
        };
        mappings = [
          {
            kind = "Value";
            spec = {
              value = "0";
              result = {
                value = "FAIL";
                color = "#e02f44";
              };
            };
          }
          {
            kind = "Value";
            spec = {
              value = "1";
              result = {
                value = "OK";
                color = "#299c46";
              };
            };
          }
        ];
      };
      kopiaAge = statPanel {
        name = "Time Since Last Kopia Success";
        expr = "time() - last_over_time(kopia_last_success_timestamp_seconds[48h])";
        legend = "{{instance}} ({{operation}})";
        unit = "seconds";
        thresholds = {
          defaultColor = "#299c46";
          steps = [
            {
              value = 93600;
              color = "#eab839";
            }
            {
              value = 172800;
              color = "#e02f44";
            }
          ];
        };
      };
      b2PollerAge = statPanel {
        name = "Time Since Last B2 Poll";
        expr = "time() - last_over_time(b2_metrics_last_success_timestamp_seconds[48h])";
        legend = "b2-metrics";
        unit = "seconds";
        thresholds = {
          defaultColor = "#299c46";
          steps = [
            {
              value = 25200;
              color = "#eab839";
            }
            {
              value = 43200;
              color = "#e02f44";
            }
          ];
        };
      };
      kopiaDuration = timeSeriesPanel {
        name = "Kopia Run Duration";
        expr = "kopia_last_run_duration_seconds";
        legend = "{{instance}} ({{operation}})";
        unit = "seconds";
      };
      b2BucketBytes = timeSeriesPanel {
        name = "B2 Bucket Size";
        expr = "b2_bucket_bytes";
        legend = "{{bucket}}";
        unit = "bytes";
      };
      b2BucketObjects = timeSeriesPanel {
        name = "B2 Bucket Objects";
        expr = "b2_bucket_objects";
        legend = "{{bucket}}";
      };
      b2Requests = timeSeriesPanel {
        name = "B2 Requests (6h increase)";
        expr = "increase(b2_requests_total[6h])";
        legend = "{{bucket}} {{operation}} {{status}}";
      };
      b2SentBytes = timeSeriesPanel {
        name = "B2 Bytes Sent (6h increase)";
        expr = "increase(b2_sent_bytes_total[6h])";
        legend = "{{bucket}} {{operation}}";
        unit = "bytes";
      };
    };
    layouts = [
      {
        kind = "Grid";
        spec = {
          display.title = "Kopia & Poller Health";
          items = [
            {
              x = 0;
              y = 0;
              width = 8;
              height = 5;
              content = ref "kopiaSuccess";
            }
            {
              x = 8;
              y = 0;
              width = 8;
              height = 5;
              content = ref "kopiaAge";
            }
            {
              x = 16;
              y = 0;
              width = 8;
              height = 5;
              content = ref "b2PollerAge";
            }
            {
              x = 0;
              y = 5;
              width = 24;
              height = 7;
              content = ref "kopiaDuration";
            }
          ];
        };
      }
      {
        kind = "Grid";
        spec = {
          display.title = "Backblaze B2";
          items = [
            {
              x = 0;
              y = 0;
              width = 12;
              height = 8;
              content = ref "b2BucketBytes";
            }
            {
              x = 12;
              y = 0;
              width = 12;
              height = 8;
              content = ref "b2BucketObjects";
            }
            {
              x = 0;
              y = 8;
              width = 12;
              height = 8;
              content = ref "b2Requests";
            }
            {
              x = 12;
              y = 8;
              width = 12;
              height = 8;
              content = ref "b2SentBytes";
            }
          ];
        };
      }
    ];
  };
}
