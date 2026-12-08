{ mkDashboard, row, stat, timeseries, upDownMappings, upDownThresholds, vrrpMasterExpr, vrrpMasterMappings, vrrpMasterThresholds, ... }:
mkDashboard {
  uid = "nixfiles-home-router-ha";
  title = "Home Router HA (Keepalived, WAN, NAT, DHCP & DNS)";
  tags = [ "home" "keepalived" "vrrp" "kea" "pdns" ];
  panels = [
    (row "Active Master & Router Health")
    (stat {
      title = "IPv4 Master";
      expr = vrrpMasterExpr "v4";
      w = 4;
      colorMode = "background";
      mappings = vrrpMasterMappings;
      thresholds = vrrpMasterThresholds;
    })
    (stat {
      title = "IPv6 Master";
      expr = vrrpMasterExpr "v6";
      w = 4;
      colorMode = "background";
      mappings = vrrpMasterMappings;
      thresholds = vrrpMasterThresholds;
    })
    (stat {
      title = "river WAN Online";
      expr = "home_router_wan_online{instance=\"river\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "stream WAN Online";
      expr = "home_router_wan_online{instance=\"stream\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "radvd Active Routers";
      expr = "count(node_systemd_unit_state{instance=~\"river|stream\", name=\"radvd.service\", state=\"active\"} == 1) or vector(0)";
      w = 4;
      thresholds = {
        mode = "absolute";
        steps = [
          { color = "red"; value = null; }
          { color = "green"; value = 1; }
          { color = "red"; value = 2; }
        ];
      };
    })
    (stat {
      title = "IPsec Active Routers";
      expr = "count(node_systemd_unit_state{instance=~\"river|stream\", name=\"ipsec.service\", state=\"active\"} == 1) or vector(0)";
      w = 4;
      thresholds = {
        mode = "absolute";
        steps = [
          { color = "red"; value = null; }
          { color = "yellow"; value = 1; }
          { color = "green"; value = 2; }
        ];
      };
    })

    (row "VRRP Ownership, VIPs & WAN History")
    (timeseries {
      title = "VRRP Master State (1=MASTER, 0=BACKUP)";
      min = 0;
      max = 1;
      targets = [
        {
          expr = "keepalived_vrrp_master";
          legend = "{{instance}} {{exported_instance}}";
        }
      ];
    })
    (timeseries {
      title = "VIPs Present vs Expected";
      targets = [
        {
          expr = "keepalived_vrrp_vips_present";
          legend = "{{instance}} {{exported_instance}} present";
        }
        {
          expr = "keepalived_vrrp_vips_expected";
          legend = "{{instance}} {{exported_instance}} expected";
        }
      ];
    })
    (timeseries {
      title = "WAN Online & Keepalived History";
      min = 0;
      max = 1;
      w = 24;
      h = 6;
      targets = [
        {
          expr = "home_router_wan_online";
          legend = "{{instance}} WAN";
        }
        {
          expr = "keepalived_up";
          legend = "{{instance}} keepalived";
        }
      ];
    })

    (row "WAN, VLAN Traffic & NAT Conntrack")
    (timeseries {
      title = "WAN Throughput (river vs stream)";
      unit = "Bps";
      targets = [
        {
          expr = "rate(node_network_receive_bytes_total{instance=~\"river|stream\", device=\"wan\"}[5m])";
          legend = "{{instance}} RX";
        }
        {
          expr = "rate(node_network_transmit_bytes_total{instance=~\"river|stream\", device=\"wan\"}[5m])";
          legend = "{{instance}} TX";
        }
      ];
    })
    (timeseries {
      title = "LAN & Mesh VLAN Throughput";
      unit = "Bps";
      targets = [
        {
          expr = "sum by (instance, device) (rate(node_network_receive_bytes_total{instance=~\"river|stream\", device=~\"lan-hi|lan-lo|lan-untrusted|mesh\"}[5m]) + rate(node_network_transmit_bytes_total{instance=~\"river|stream\", device=~\"lan-hi|lan-lo|lan-untrusted|mesh\"}[5m]))";
          legend = "{{instance}} {{device}}";
        }
      ];
    })
    (timeseries {
      title = "NAT Conntrack Active Entries & Utilization";
      targets = [
        {
          expr = "node_nf_conntrack_entries{instance=~\"river|stream\"}";
          legend = "{{instance}} entries";
        }
        {
          expr = "(node_nf_conntrack_entries{instance=~\"river|stream\"} / node_nf_conntrack_entries_limit{instance=~\"river|stream\"}) * 100";
          legend = "{{instance}} % limit";
        }
      ];
      overrides = [
        {
          matcher = { id = "byRegexp"; options = "/% limit$/"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "percent"; }
            { id = "min"; value = 0; }
            { id = "max"; value = 100; }
          ];
        }
      ];
    })
    (timeseries {
      title = "Router Interface Drops & Errors / sec";
      targets = [
        {
          expr = "rate(node_network_receive_drop_total{instance=~\"river|stream\", device=~\"wan|lan-.*|mesh\"}[5m]) + rate(node_network_transmit_drop_total{instance=~\"river|stream\", device=~\"wan|lan-.*|mesh\"}[5m]) + rate(node_network_receive_errs_total{instance=~\"river|stream\", device=~\"wan|lan-.*|mesh\"}[5m]) + rate(node_network_transmit_errs_total{instance=~\"river|stream\", device=~\"wan|lan-.*|mesh\"}[5m])";
          legend = "{{instance}} {{device}}";
        }
      ];
    })

    (row "Home DHCP (Kea) & DNS (PowerDNS)")
    (timeseries {
      title = "Kea DHCPv4 Assigned Leases by Subnet";
      targets = [
        {
          expr = "kea_dhcp4_addresses_assigned_total{instance=~\"river|stream\", pool=\"\"}";
          legend = "{{instance}} {{subnet}}";
        }
      ];
    })
    (timeseries {
      title = "Kea DHCPv4 Packets / min";
      targets = [
        {
          expr = "sum by (instance) (rate(kea_dhcp4_packets_received_total{instance=~\"river|stream\"}[5m])) * 60";
          legend = "{{instance}} RX/min";
        }
        {
          expr = "sum by (instance) (rate(kea_dhcp4_packets_sent_total{instance=~\"river|stream\"}[5m])) * 60";
          legend = "{{instance}} TX/min";
        }
      ];
    })
    (timeseries {
      title = "PowerDNS Recursor QPS (river vs stream)";
      unit = "reqps";
      targets = [
        {
          expr = "rate(pdns_recursor_questions{instance=~\"river|stream\"}[5m]) + rate(pdns_recursor_ipv6_questions{instance=~\"river|stream\"}[5m])";
          legend = "{{instance}} QPS";
        }
      ];
    })
    (timeseries {
      title = "Home DNS VIP & Router Probe Latency";
      unit = "s";
      targets = [
        {
          expr = "probe_duration_seconds{job=\"blackbox-dns-recursive\", site=\"home\"} and probe_success{job=\"blackbox-dns-recursive\", site=\"home\"} == 1";
          legend = "{{instance}}";
        }
      ];
    })
  ];
}
