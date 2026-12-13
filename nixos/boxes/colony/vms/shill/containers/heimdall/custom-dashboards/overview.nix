{ mkDashboard, row, stat, timeseries, table, upDownMappings, okWarnCrit, vrrpMasterExpr, vrrpMasterMappings, vrrpMasterThresholds, ... }:
mkDashboard {
  uid = "nixfiles-overview";
  title = "Infrastructure Overview";
  tags = [ "overview" "home" ];
  panels = [
    (row "Global Health")
    (stat {
      title = "Targets Up";
      expr = "count(up{role!=\"workstation\"} == 1)";
      w = 3;
      thresholds = { mode = "absolute"; steps = [ { color = "green"; value = null; } ]; };
    })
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
      title = "Disk / NVMe Warnings";
      expr = "(count(smartctl_device_smart_status == 0) or vector(0)) + (count(smartctl_device_critical_warning > 0) or vector(0)) + (count(spdk_nvme_critical_warning > 0) or vector(0))";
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
      title = "BGP Peers Down";
      expr = "count(bird_protocol_up{proto=\"BGP\"} == 0) or vector(0)";
      w = 3;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "VMs Running";
      expr = "count(node_systemd_unit_state{role=\"hypervisor\", name=~\"vm@.*\", state=\"active\"} == 1)";
      w = 3;
    })

    (row "Physical Hosts & Hypervisors")
    (timeseries {
      title = "Physical Hosts — CPU Utilization (%)";
      unit = "percent";
      w = 8;
      h = 7;
      min = 0;
      max = 100;
      targets = [
        {
          expr = "100 - avg by (instance) (rate(node_cpu_seconds_total{hardware=\"physical\", role!=\"workstation\", mode=\"idle\"}[5m])) * 100";
          legend = "{{instance}}";
        }
      ];
    })
    (timeseries {
      title = "Physical Hosts — Memory Used (%)";
      unit = "percent";
      w = 8;
      h = 7;
      min = 0;
      max = 100;
      targets = [
        {
          expr = "(1 - node_memory_MemAvailable_bytes{hardware=\"physical\", role!=\"workstation\"} / node_memory_MemTotal_bytes{hardware=\"physical\", role!=\"workstation\"}) * 100";
          legend = "{{instance}}";
        }
      ];
    })
    (timeseries {
      title = "Physical Hosts — CPU & Drive Thermals";
      unit = "celsius";
      w = 8;
      h = 7;
      targets = [
        {
          expr = "topk by (instance) (1, (node_hwmon_temp_celsius{hardware=\"physical\", role!=\"workstation\", chip!~\"nvme_.*|ctl_nvme.*\"} > 0) * on(instance, chip) group_left(chip_name) node_hwmon_chip_names * on(instance, chip, sensor) group_left(label) node_hwmon_sensor_label)";
          legend = "{{instance}} {{chip_name}} ({{label}})";
        }
        {
          expr = "topk by (instance) (1, smartctl_device_temperature{hardware=\"physical\", role!=\"workstation\", temperature_type=\"current\"})";
          legend = "{{instance}} /dev/{{device}}";
        }
        {
          expr = "topk(1, spdk_nvme_temperature_celsius)";
          legend = "cellar SPDK {{controller}}";
        }
      ];
    })
    (table {
      title = "Hypervisor VMs (colony & palace)";
      w = 8;
      h = 7;
      sortBy = [ { displayName = "Active"; desc = false; } ];
      targets = [
        { expr = "node_systemd_unit_state{role=\"hypervisor\", name=~\"vm@.*\", state=\"active\"}"; }
      ];
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; job = true; role = true; hardware = true; state = true; type = true; };
            renameByName = { instance = "Hypervisor"; name = "VM Unit"; site = "Site"; Value = "Active"; };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Active"; };
          properties = [
            { id = "mappings"; value = upDownMappings; }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
      ];
    })
    (timeseries {
      title = "Storage Throughput: SPDK vs Hypervisors vs Garage";
      unit = "Bps";
      w = 8;
      h = 7;
      targets = [
        {
          expr = "sum(rate(spdk_bdev_bytes_read_total[5m]) + rate(spdk_bdev_bytes_written_total[5m]))";
          legend = "cellar SPDK";
        }
        {
          expr = "sum by (instance) (rate(node_disk_read_bytes_total{role=\"hypervisor\"}[5m]) + rate(node_disk_written_bytes_total{role=\"hypervisor\"}[5m]))";
          legend = "{{instance}} disk";
        }
        {
          expr = "rate(block_bytes_read{job=\"garage\"}[5m]) + rate(block_bytes_written{job=\"garage\"}[5m])";
          legend = "object Garage";
        }
      ];
    })
    (timeseries {
      title = "Home UPS Power (W) & Load (%)";
      unit = "watt";
      w = 8;
      h = 7;
      targets = [
        {
          expr = "upsAdvOutputActivePower{job=\"snmp-ups\"}";
          legend = "Power (W)";
        }
        {
          expr = "upsAdvOutputLoad{job=\"snmp-ups\"}";
          legend = "Load (%)";
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Load (%)"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "percent"; }
          ];
        }
      ];
    })

    (row "Compute & Capacity Across All Boxes")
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
    (timeseries {
      title = "Disk & Thin-Pool Used (%) — Top 8";
      unit = "percent";
      w = 8;
      h = 8;
      min = 0;
      max = 100;
      targets = [
        {
          expr = "topk(5, topk by (instance, device) (1, (1 - node_filesystem_avail_bytes{container!=\"true\", fstype!~\"tmpfs|overlay|ramfs|squashfs|vfat|nfs.*\", mountpoint!~\"^/(etc|var|run|nix/store|nix/var).*\"} / node_filesystem_size_bytes{container!=\"true\", fstype!~\"tmpfs|overlay|ramfs|squashfs|vfat|nfs.*\", mountpoint!~\"^/(etc|var|run|nix/store|nix/var).*\"}) * 100))";
          legend = "{{instance}} ({{mountpoint}})";
        }
        {
          expr = "lvm_thin_pool_data_percent";
          legend = "{{instance}} {{vg}}/{{lv}} thin";
        }
      ];
    })

    (row "Network, Mesh & Latency")
    (timeseries {
      title = "Inter-Site Mesh Latency (source → target)";
      unit = "s";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "probe_duration_seconds{job=\"blackbox-icmp-mesh\"} and probe_success{job=\"blackbox-icmp-mesh\"} == 1";
          legend = "{{source}} ({{source_site}}) → {{target_name}}";
        }
      ];
    })
    (timeseries {
      title = "Edge & Mesh Demand: Nginx, DNS, Mesh & WireGuard";
      unit = "reqps";
      w = 12;
      h = 8;
      targets = [
        {
          expr = "sum(rate(nginx_vts_server_requests_total{host!=\"*\"}[5m]))";
          legend = "Nginx RPS";
        }
        {
          expr = "sum(rate(pdns_recursor_questions[5m]) + rate(pdns_recursor_ipv6_questions[5m]))";
          legend = "DNS Recursor QPS";
        }
        {
          expr = "sum(rate(pdns_auth_udp_queries[5m]) + rate(pdns_auth_tcp_queries[5m]))";
          legend = "DNS Auth QPS";
        }
        {
          expr = "sum(rate(node_network_receive_bytes_total{device=\"mesh\"}[5m]) + rate(node_network_transmit_bytes_total{device=\"mesh\"}[5m])) / 2";
          legend = "Mesh VXLAN B/s";
        }
        {
          expr = "sum(rate(wireguard_received_bytes_total[5m]) + rate(wireguard_sent_bytes_total[5m]))";
          legend = "WireGuard B/s";
        }
      ];
      overrides = [
        {
          matcher = { id = "byRegexp"; options = "/B\\/s$/"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "Bps"; }
          ];
        }
      ];
    })

    (row "Services & Exceptions")
    (timeseries {
      title = "Core Application Activity";
      unit = "ops";
      w = 12;
      h = 8;
      targets = [
        { expr = "sum(rate(pg_stat_database_xact_commit[5m]))"; legend = "PostgreSQL commits/s"; }
        { expr = "sum(rate(synapse_http_server_response_count_total{job=\"synapse\"}[5m]))"; legend = "Synapse HTTP/s"; }
        { expr = "sum(rate(api_s3_request_counter{job=\"garage\"}[5m]))"; legend = "Garage S3/s"; }
        { expr = "sum(rate(homeassistant_state_change_total{job=\"home-assistant\"}[5m]))"; legend = "Home Assistant events/s"; }
        { expr = "sum(rate(anubis_policy_results[5m]))"; legend = "Anubis checks/s"; }
      ];
    })
    (table {
      title = "Down Targets & Failing Probes (Excl. Workstations)";
      w = 12;
      h = 8;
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
  ];
}
