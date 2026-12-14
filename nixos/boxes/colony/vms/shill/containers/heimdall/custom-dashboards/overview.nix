{ mkDashboard, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, vrrpMasterExpr, vrrpMasterMappings, vrrpMasterThresholds, ... }:
let
  fsFilter = "container!=\"true\", fstype!~\"tmpfs|overlay|ramfs|squashfs|vfat|nfs.*\", mountpoint!~\"^/(etc|var|run|nix/store|nix/var).*\"";
  physical = "hardware=\"physical\", role!=\"workstation\"";

  day = 86400;

  # Green when high, for remaining-time stats.
  lowIsBad = warn: ok: {
    mode = "absolute";
    steps = [
      { color = "red"; value = null; }
      { color = "yellow"; value = warn; }
      { color = "green"; value = ok; }
    ];
  };

  cellColumn = name: unit: thresholds: {
    matcher = { id = "byName"; options = name; };
    properties = [
      { id = "unit"; value = unit; }
      { id = "thresholds"; value = thresholds; }
      { id = "custom.cellOptions"; value = { type = "color-background"; }; }
    ];
  };
in
mkDashboard {
  uid = "nixfiles-overview";
  title = "Infrastructure Overview";
  tags = [ "overview" "home" ];
  panels = [
    (row "Health")
    (stat {
      title = "Targets Down";
      expr = "count(up{role!=\"workstation\"} == 0) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Probes Failing";
      expr = "count(probe_success == 0) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Failed Units";
      expr = "count(node_systemd_unit_state{state=\"failed\", role!=\"workstation\"} == 1) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "BGP Peers Down";
      expr = "count(bird_protocol_up{proto=\"BGP\"} == 0) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Home IPv4 Master";
      expr = vrrpMasterExpr "v4";
      w = 3;
      colorMode = "background";
      mappings = vrrpMasterMappings;
      thresholds = vrrpMasterThresholds;
    })
    (stat {
      title = "Home IPv6 Master";
      expr = vrrpMasterExpr "v6";
      w = 3;
      colorMode = "background";
      mappings = vrrpMasterMappings;
      thresholds = vrrpMasterThresholds;
    })
    (stat {
      title = "Home WANs Online";
      expr = "sum(home_router_wan_online) or vector(0)";
      w = 3;
      thresholds = lowIsBad 1 2;
    })
    (stat {
      title = "Reboots (24h)";
      expr = "count(time() - node_boot_time_seconds{role!=\"workstation\"} < ${toString day}) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1000;
    })

    (stat {
      title = "Disk / NVMe Warnings";
      expr = "(count(smartctl_device_smart_status == 0) or vector(0)) + (count(smartctl_device_critical_warning > 0) or vector(0)) + (count(spdk_nvme_critical_warning > 0) or vector(0))";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Full Within 7d";
      expr = "(count(predict_linear(node_filesystem_avail_bytes{${fsFilter}}[6h], 7 * ${toString day}) < 0) or vector(0))"
        + " + (count(predict_linear(lvm_thin_pool_data_percent[6h], 7 * ${toString day}) > 100) or vector(0))"
        + " + (count(predict_linear(lvm_thin_pool_metadata_percent[6h], 7 * ${toString day}) > 100) or vector(0))";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Oldest Backup";
      expr = "max(time() - borgthin_job_last_success_timestamp_seconds)";
      unit = "s";
      w = 3;
      thresholds = okWarnCrit (26 * 3600) (2 * day);
    })
    (stat {
      title = "Soonest TLS Expiry";
      expr = "min(probe_ssl_earliest_cert_expiry - time())";
      unit = "s";
      w = 3;
      thresholds = lowIsBad (7 * day) (14 * day);
    })
    (stat {
      title = "VMs Not Active";
      expr = "count(node_systemd_unit_state{role=\"hypervisor\", name=~\"vm@.*\", state=\"active\"} == 0) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Home UPS";
      expr = "upsBasicOutputStatus{job=\"snmp-ups\", upsBasicOutputStatus=\"onLine\"}";
      w = 3;
      colorMode = "background";
      mappings = [
        {
          type = "value";
          options = {
            "0" = { text = "ON BATTERY"; color = "red"; };
            "1" = { text = "ON LINE"; color = "green"; };
          };
        }
      ];
      thresholds = upDownThresholds;
    })
    (stat {
      title = "UPS Runtime";
      expr = "upsAdvBatteryRunTimeRemaining_seconds{job=\"snmp-ups\"}";
      unit = "s";
      w = 3;
      thresholds = lowIsBad 300 600;
    })
    (stat {
      title = "UPS Load";
      expr = "upsAdvOutputLoad{job=\"snmp-ups\"}";
      unit = "percent";
      w = 3;
      thresholds = okWarnCrit 70 85;
    })

    (row "Exceptions")
    (table {
      title = "Down Targets & Failing Probes (Excl. Workstations)";
      w = 12;
      h = 7;
      sortBy = [ { displayName = "job"; desc = false; } ];
      targets = [
        { expr = "(up{role!=\"workstation\"} == 0) or (probe_success == 0)"; }
      ];
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; };
            renameByName = { Value = "Status"; };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Status"; };
          properties = [
            { id = "mappings"; value = upDownMappings; }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
      ];
    })
    (table {
      title = "Failed systemd Units (Excl. Workstations)";
      w = 12;
      h = 7;
      sortBy = [ { displayName = "Box"; desc = false; } ];
      targets = [
        { expr = "node_systemd_unit_state{state=\"failed\", role!=\"workstation\"} == 1"; }
      ];
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; job = true; state = true; type = true; hardware = true; role = true; Value = true; };
            renameByName = { instance = "Box"; site = "Site"; name = "Unit"; };
          };
        }
      ];
    })

    (row "Capacity")
    (timeseries {
      title = "CPU Utilization (%) — Top 8 Boxes";
      unit = "percent";
      w = 8;
      h = 8;
      min = 0;
      max = 100;
      targets = [
        {
          expr = "topk(8, 100 - avg by (instance) (rate(node_cpu_seconds_total{mode=\"idle\"}[5m])) * 100)";
          legend = "{{instance}}";
        }
      ];
    })
    (timeseries {
      title = "Memory Used (%) — Top 8 Boxes";
      unit = "percent";
      w = 8;
      h = 8;
      min = 0;
      max = 100;
      targets = [
        {
          expr = "topk(8, (1 - node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes) * 100)";
          legend = "{{instance}}";
        }
      ];
    })
    (table {
      title = "Fullest Filesystems & Thin Pools";
      w = 8;
      h = 8;
      sortBy = [ { displayName = "Used"; desc = true; } ];
      targets = [
        {
          expr = "topk(10, label_replace(topk by (instance, device) (1, (1 - node_filesystem_avail_bytes{${fsFilter}} / node_filesystem_size_bytes{${fsFilter}}) * 100), \"volume\", \"$1\", \"mountpoint\", \"(.*)\")"
            + " or label_replace(label_join(lvm_thin_pool_data_percent, \"volume\", \"/\", \"vg\", \"lv\"), \"volume\", \"$1 data\", \"volume\", \"(.*)\")"
            + " or label_replace(label_join(lvm_thin_pool_metadata_percent, \"volume\", \"/\", \"vg\", \"lv\"), \"volume\", \"$1 metadata\", \"volume\", \"(.*)\"))";
        }
      ];
      transformations = [
        { id = "filterFieldsByName"; options.include.names = [ "instance" "volume" "Value" ]; }
        {
          id = "organize";
          options.renameByName = { instance = "Box"; volume = "Volume"; Value = "Used"; };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Used"; };
          properties = [
            { id = "unit"; value = "percent"; }
            { id = "min"; value = 0; }
            { id = "max"; value = 100; }
            { id = "thresholds"; value = okWarnCrit 80 90; }
            { id = "custom.cellOptions"; value = { type = "gauge"; mode = "gradient"; }; }
          ];
        }
      ];
    })
    (table {
      title = "Physical Hosts";
      w = 24;
      h = 7;
      sortBy = [ { displayName = "Host"; desc = false; } ];
      targets = [
        { expr = "100 - avg by (instance) (rate(node_cpu_seconds_total{${physical}, mode=\"idle\"}[5m])) * 100"; }
        { expr = "max by (instance) ((1 - node_memory_MemAvailable_bytes{${physical}} / node_memory_MemTotal_bytes{${physical}}) * 100)"; }
        { expr = "max by (instance) (node_hwmon_temp_celsius{${physical}, chip!~\"nvme_.*|ctl_nvme.*\"} > 0)"; }
        # `cellar`'s SPDK drives are passed through from `palace`, so count them there.
        { expr = "max by (instance) (smartctl_device_temperature{${physical}, temperature_type=\"current\"} or label_replace(spdk_nvme_temperature_celsius, \"instance\", \"palace\", \"instance\", \"cellar\"))"; }
        { expr = "max by (instance) (time() - node_boot_time_seconds{${physical}})"; }
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; };
            renameByName = {
              instance = "Host";
              "Value #A" = "CPU";
              "Value #B" = "Memory";
              "Value #C" = "Max CPU / Board Temp";
              "Value #D" = "Max Drive Temp";
              "Value #E" = "Uptime";
            };
          };
        }
      ];
      overrides = [
        (cellColumn "CPU" "percent" (okWarnCrit 80 90))
        (cellColumn "Memory" "percent" (okWarnCrit 85 95))
        (cellColumn "Max CPU / Board Temp" "celsius" (okWarnCrit 85 95))
        (cellColumn "Max Drive Temp" "celsius" (okWarnCrit 55 65))
        {
          matcher = { id = "byName"; options = "Uptime"; };
          properties = [ { id = "unit"; value = "s"; } ];
        }
      ];
    })

    (row "Traffic & Latency")
    (timeseries {
      title = "WAN & Mesh Throughput (in +, out −)";
      unit = "bps";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "rate(node_network_receive_bytes_total{device=~\"wan|mesh\"}[5m]) * 8";
          legend = "{{instance}} {{device}} in";
        }
        {
          expr = "-rate(node_network_transmit_bytes_total{device=~\"wan|mesh\"}[5m]) * 8";
          legend = "{{instance}} {{device}} out";
        }
      ];
    })
    (timeseries {
      title = "Inter-Site Mesh Latency — Worst 8 Paths";
      unit = "s";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "topk(8, probe_duration_seconds{job=\"blackbox-icmp-mesh\"} and probe_success{job=\"blackbox-icmp-mesh\"} == 1)";
          legend = "{{source}} ({{source_site}}) → {{target_name}}";
        }
      ];
    })
    (timeseries {
      title = "Edge Requests";
      unit = "reqps";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "sum(rate(nginx_vts_server_requests_total{host!=\"*\"}[5m]))";
          legend = "Nginx";
        }
        {
          expr = "sum(rate(pdns_recursor_questions[5m]) + rate(pdns_recursor_ipv6_questions[5m]))";
          legend = "DNS recursor";
        }
        {
          expr = "sum(rate(pdns_auth_udp_queries[5m]) + rate(pdns_auth_tcp_queries[5m]))";
          legend = "DNS authoritative";
        }
      ];
    })
    (timeseries {
      title = "Error Rates";
      unit = "reqps";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "sum(rate(nginx_vts_server_requests_total{host!=\"*\", code=\"5xx\"}[5m])) or vector(0)";
          legend = "Nginx 5xx";
        }
        {
          expr = "sum(rate(synapse_http_server_responses_total{job=\"synapse\", code=~\"5..\"}[5m])) or vector(0)";
          legend = "Synapse 5xx";
        }
        {
          expr = "sum(rate(api_s3_error_counter{job=\"garage\"}[5m])) or vector(0)";
          legend = "Garage S3 errors";
        }
      ];
    })
  ];
}
