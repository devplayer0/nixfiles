{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-home-assistant";
  title = "Home Assistant";
  tags = [ "home" "home-assistant" ];
  panels = [
    (row "Overview")
    (stat {
      title = "Home Assistant Up";
      expr = "up{job=\"home-assistant\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Entities Available";
      expr = "count(homeassistant_entity_available{job=\"home-assistant\"} == 1)";
      w = 5;
    })
    (stat {
      title = "Entities Unavailable";
      expr = "count(homeassistant_entity_available{job=\"home-assistant\"} == 0) or vector(0)";
      w = 5;
      thresholds = okWarnCrit 1 5;
    })
    (stat {
      title = "State Changes / min";
      expr = "sum(rate(homeassistant_state_change_total{job=\"home-assistant\"}[5m])) * 60";
      w = 5;
    })
    (stat {
      title = "Resident Memory";
      expr = "process_resident_memory_bytes{job=\"home-assistant\"}";
      unit = "bytes";
      w = 5;
    })

    (row "Sensors & Activity")
    (timeseries {
      title = "Power Draw (W)";
      unit = "watt";
      targets = [
        {
          expr = "homeassistant_sensor_power_w{job=\"home-assistant\"}";
          legend = "{{friendly_name}}";
        }
      ];
    })
    (timeseries {
      title = "Battery Levels (%)";
      unit = "percent";
      min = 0;
      max = 100;
      targets = [
        {
          expr = "homeassistant_sensor_battery_percent{job=\"home-assistant\"}";
          legend = "{{friendly_name}}";
        }
      ];
    })
    (timeseries {
      title = "Automation Triggers & State Changes / min";
      targets = [
        { expr = "sum(rate(homeassistant_automation_triggered_count_total{job=\"home-assistant\"}[5m])) * 60"; legend = "automations/min"; }
        { expr = "sum(rate(homeassistant_state_change_total{job=\"home-assistant\"}[5m])) * 60"; legend = "state changes/min"; }
      ];
    })
    (timeseries {
      title = "Process CPU & Memory";
      unit = "bytes";
      targets = [
        { expr = "process_resident_memory_bytes{job=\"home-assistant\"}"; legend = "RSS"; }
      ];
    })
  ];
}
