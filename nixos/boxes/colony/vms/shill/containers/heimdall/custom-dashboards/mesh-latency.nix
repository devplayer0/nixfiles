{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-mesh-latency";
  title = "Mesh & Site Latency";
  tags = [ "mesh" "latency" "network" "as211024" ];
  vars = [
    (queryVar {
      name = "source";
      label = "Probe Source";
      query = "label_values(probe_duration_seconds{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\"}, source)";
    })
  ];
  panels = [
    (row "Site-to-Site & Internet Latency Summary (15m)")
    (table {
      title = "Average & p95 RTT and Probe Success by Path";
      w = 24;
      h = 10;
      sortBy = [ { displayName = "Avg RTT"; desc = true; } ];
      targets = [
        { expr = "avg by (source, source_site, target_name, job) (avg_over_time((probe_duration_seconds{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\", source=~\"$source\"} and probe_success{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\", source=~\"$source\"} == 1)[15m:30s]))"; }
        { expr = "avg by (source, source_site, target_name, job) (quantile_over_time(0.95, (probe_duration_seconds{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\", source=~\"$source\"} and probe_success{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\", source=~\"$source\"} == 1)[15m:30s]))"; }
        { expr = "avg by (source, source_site, target_name, job) (avg_over_time(probe_success{job=~\"blackbox-icmp-mesh|blackbox-icmp-internet\", source=~\"$source\"}[15m]))"; }
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; };
            renameByName = {
              source = "Source";
              source_site = "Site";
              target_name = "Destination";
              job = "Probe Group";
              "Value #A" = "Avg RTT";
              "Value #B" = "p95 RTT";
              "Value #C" = "Success";
            };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Avg RTT"; };
          properties = [ { id = "unit"; value = "s"; } ];
        }
        {
          matcher = { id = "byName"; options = "p95 RTT"; };
          properties = [ { id = "unit"; value = "s"; } ];
        }
        {
          matcher = { id = "byName"; options = "Success"; };
          properties = [
            { id = "unit"; value = "percentunit"; }
            {
              id = "thresholds";
              value = {
                mode = "absolute";
                steps = [
                  { color = "red"; value = null; }
                  { color = "yellow"; value = 0.95; }
                  { color = "green"; value = 0.995; }
                ];
              };
            }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
      ];
    })

    (row "Latency Over Time")
    (timeseries {
      title = "Inter-Site Mesh Latency";
      unit = "s";
      targets = [
        {
          expr = "probe_duration_seconds{job=\"blackbox-icmp-mesh\", source=~\"$source\"} and probe_success{job=\"blackbox-icmp-mesh\", source=~\"$source\"} == 1";
          legend = "{{source}} ({{source_site}}) → {{target_name}}";
        }
      ];
    })
    (timeseries {
      title = "Internet Latency by Site (IPv4)";
      unit = "s";
      targets = [
        {
          expr = "probe_duration_seconds{job=\"blackbox-icmp-internet\", ip_version=\"4\", source=~\"$source\"} and probe_success{job=\"blackbox-icmp-internet\", ip_version=\"4\", source=~\"$source\"} == 1";
          legend = "{{source}} ({{source_site}}) → {{target_name}}";
        }
      ];
    })
    (timeseries {
      title = "Internet Latency by Site (IPv6)";
      unit = "s";
      targets = [
        {
          expr = "probe_duration_seconds{job=\"blackbox-icmp-internet\", ip_version=\"6\", source=~\"$source\"} and probe_success{job=\"blackbox-icmp-internet\", ip_version=\"6\", source=~\"$source\"} == 1";
          legend = "{{source}} ({{source_site}}) → {{target_name}}";
        }
      ];
    })
    (timeseries {
      title = "Public HTTPS Probe Latency — Top 10 Slowest";
      unit = "s";
      targets = [
        {
          expr = "topk(10, probe_duration_seconds{job=\"blackbox-http\"} and probe_success{job=\"blackbox-http\"} == 1)";
          legend = "{{instance}}";
        }
      ];
    })

    (row "AS211024 Mesh Fabric (VXLAN, IPsec & WireGuard)")
    (timeseries {
      title = "Mesh VXLAN Throughput (RX / TX)";
      unit = "Bps";
      targets = [
        {
          expr = "rate(node_network_receive_bytes_total{device=\"mesh\"}[5m])";
          legend = "{{instance}} RX";
        }
        {
          expr = "rate(node_network_transmit_bytes_total{device=\"mesh\"}[5m])";
          legend = "{{instance}} TX";
        }
      ];
    })
    (timeseries {
      title = "Mesh VXLAN Packet Rate, Drops & Errors";
      unit = "pps";
      targets = [
        {
          expr = "rate(node_network_receive_packets_total{device=\"mesh\"}[5m]) + rate(node_network_transmit_packets_total{device=\"mesh\"}[5m])";
          legend = "{{instance}} pps";
        }
        {
          expr = "rate(node_network_receive_drop_total{device=\"mesh\"}[5m]) + rate(node_network_transmit_drop_total{device=\"mesh\"}[5m]) + rate(node_network_receive_errs_total{device=\"mesh\"}[5m]) + rate(node_network_transmit_errs_total{device=\"mesh\"}[5m])";
          legend = "{{instance}} drops/errs";
        }
      ];
    })
    (table {
      title = "Mesh IPsec Service State";
      w = 12;
      h = 7;
      sortBy = [ { displayName = "Active"; desc = false; } ];
      targets = [
        { expr = "node_systemd_unit_state{name=\"ipsec.service\", state=\"active\"}"; }
      ];
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; job = true; state = true; type = true; hardware = true; };
            renameByName = { instance = "Box"; site = "Site"; name = "Unit"; Value = "Active"; };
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
      title = "WireGuard Tunnel Throughput";
      unit = "Bps";
      w = 12;
      h = 7;
      targets = [
        {
          expr = "sum by (instance, interface) (rate(wireguard_received_bytes_total[5m]) + rate(wireguard_sent_bytes_total[5m]))";
          legend = "{{instance}} {{interface}}";
        }
      ];
    })
  ];
}
