{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-routinator";
  title = "RPKI / Routinator";
  tags = [ "rpki" "routinator" "bgp" ];
  vars = [
    (queryVar { name = "instance"; label = "Box"; query = "label_values(routinator_last_update_done, instance)"; })
  ];
  panels = [
    (row "Validation Overview")
    (stat {
      title = "Routinator Up";
      expr = "min(up{job=\"routinator\", instance=~\"$instance\"})";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Total Valid VRPs";
      expr = "max(sum by (instance) (routinator_ta_valid_vrps_total{instance=~\"$instance\"}))";
      w = 5;
    })
    (stat {
      title = "Age Since Last Update";
      expr = "max(routinator_last_update_done{instance=~\"$instance\"})";
      unit = "s";
      w = 5;
      thresholds = okWarnCrit 1800 3600;
    })
    (stat {
      title = "Last Update Duration";
      expr = "max(routinator_last_update_duration{instance=~\"$instance\"})";
      unit = "s";
      w = 5;
    })
    (stat {
      title = "RTR Active Connections";
      expr = "sum(routinator_rtr_current_connections{instance=~\"$instance\"})";
      w = 5;
    })

    (row "VRPs, RTR & Sync")
    (timeseries {
      title = "Valid VRPs by Trust Anchor";
      targets = [
        {
          expr = "routinator_ta_valid_vrps_total{instance=~\"$instance\"}";
          legend = "{{instance}} {{name}}";
        }
      ];
    })
    (timeseries {
      title = "Stale Objects & Update Duration";
      targets = [
        { expr = "routinator_stale_objects{instance=~\"$instance\"}"; legend = "{{instance}} stale objects"; }
        { expr = "routinator_last_update_duration{instance=~\"$instance\"}"; legend = "{{instance}} update duration (s)"; }
      ];
    })
    (timeseries {
      title = "RTR Connections & Traffic";
      unit = "Bps";
      targets = [
        { expr = "rate(routinator_rtr_bytes_written{instance=~\"$instance\"}[5m])"; legend = "{{instance}} RTR tx"; }
        { expr = "rate(routinator_rtr_bytes_read{instance=~\"$instance\"}[5m])"; legend = "{{instance}} RTR rx"; }
      ];
    })
    (timeseries {
      title = "HTTP Requests / sec";
      unit = "reqps";
      targets = [
        { expr = "rate(routinator_http_requests{instance=~\"$instance\"}[5m])"; legend = "{{instance}} HTTP"; }
      ];
    })
  ];
}
