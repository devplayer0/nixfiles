{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-home-assistant";
  title = "Home Assistant & Frigate";
  tags = [ "home" "home-assistant" "frigate" ];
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

    (row "Frigate NVR")
    (stat {
      title = "Frigate Up";
      expr = "up{job=\"frigate\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Total Camera FPS";
      expr = "sum(frigate_camera_fps{job=\"frigate\"})";
      w = 5;
    })
    (stat {
      title = "Total Process FPS";
      expr = "sum(frigate_process_fps{job=\"frigate\"})";
      w = 5;
    })
    (stat {
      title = "Frigate System CPU (%)";
      expr = "frigate_cpu_usage_percent{job=\"frigate\", name=\"frigate.full_system\"}";
      unit = "percent";
      w = 5;
    })
    (stat {
      title = "Frigate Recordings Free";
      expr = "min(frigate_storage_free_bytes{job=\"frigate\", storage=~\"/var/lib/frigate/recordings|/media/frigate/recordings\"})";
      unit = "bytes";
      w = 5;
    })
    (timeseries {
      title = "Frigate Camera, Process & Skipped FPS";
      targets = [
        { expr = "frigate_camera_fps{job=\"frigate\"}"; legend = "{{camera_name}} camera"; }
        { expr = "frigate_process_fps{job=\"frigate\"}"; legend = "{{camera_name}} process"; }
        { expr = "frigate_skipped_fps{job=\"frigate\"}"; legend = "{{camera_name}} skipped"; }
      ];
    })
    (timeseries {
      title = "Frigate Storage Used & Free";
      unit = "bytes";
      targets = [
        { expr = "frigate_storage_used_bytes{job=\"frigate\"}"; legend = "{{storage}} used"; }
        { expr = "frigate_storage_free_bytes{job=\"frigate\"}"; legend = "{{storage}} free"; }
      ];
    })
    (timeseries {
      title = "Frigate CPU Usage by Process (%)";
      unit = "percent";
      targets = [
        { expr = "topk(8, frigate_cpu_usage_percent{job=\"frigate\"})"; legend = "{{name}} ({{type}})"; }
      ];
    })
    (timeseries {
      title = "Frigate Detector Inference Speed";
      unit = "s";
      targets = [
        { expr = "frigate_detector_inference_speed_seconds{job=\"frigate\"}"; legend = "{{name}}"; }
      ];
    })
  ];
}
