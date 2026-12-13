{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
let
  upsLineMappings = [
    {
      type = "value";
      options = {
        "0" = { text = "ON BATTERY / FAULT"; color = "red"; };
        "1" = { text = "ON LINE"; color = "green"; };
      };
    }
  ];

  ifOperMappings = [
    {
      type = "value";
      options = {
        "1" = { text = "UP"; color = "green"; };
        "2" = { text = "DOWN"; color = "red"; };
        "3" = { text = "TESTING"; color = "yellow"; };
        "5" = { text = "DORMANT"; color = "yellow"; };
        "6" = { text = "NOT PRESENT"; color = "gray"; };
        "7" = { text = "LOWER DOWN"; color = "orange"; };
      };
    }
  ];

  faultMappings = [
    {
      type = "value";
      options = {
        "0" = { text = "OK"; color = "green"; };
        "1" = { text = "FAULT"; color = "red"; };
      };
    }
  ];

  swSel = ''role="switch", instance=~"$switch"'';
  apSel = ''role="ap", instance=~"$ap"'';

  # Combine `ifName` and non-empty `ifAlias` into a single `port` label so legends
  # show descriptions when present without empty separators on unlabeled ports.
  withPortDesc = expr:
    ''label_replace(label_join(${expr}, "port", " - ", "ifName", "ifAlias"), "port", "$1", "port", "(.*) - $")'';
in
mkDashboard {
  uid = "nixfiles-home-network-gear";
  title = "Home Network Gear & UPS";
  tags = [ "home" "switches" "wifi" "ups" "snmp" "openwrt" ];
  vars = [
    (queryVar { name = "switch"; label = "Switch"; query = ''label_values(up{role="switch"}, instance)''; })
    (queryVar { name = "ap"; label = "AP"; query = ''label_values(up{role="ap"}, instance)''; })
  ];
  panels = [
    (row "Home UPS")
    (stat {
      title = "UPS Status";
      expr = ''upsBasicOutputStatus{job="snmp-ups", upsBasicOutputStatus="onLine"}'';
      w = 4;
      colorMode = "background";
      mappings = upsLineMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Output Power";
      expr = ''upsAdvOutputActivePower{job="snmp-ups"}'';
      unit = "watt";
      w = 4;
    })
    (stat {
      title = "UPS Load";
      expr = ''upsAdvOutputLoad{job="snmp-ups"}'';
      unit = "percent";
      w = 4;
      thresholds = okWarnCrit 70 85;
    })
    (stat {
      title = "Battery Charge";
      expr = ''upsAdvBatteryCapacity{job="snmp-ups"}'';
      unit = "percent";
      w = 4;
      thresholds = {
        mode = "absolute";
        steps = [
          { color = "red"; value = null; }
          { color = "yellow"; value = 30; }
          { color = "green"; value = 70; }
        ];
      };
    })
    (stat {
      title = "Est. Runtime";
      expr = ''upsAdvBatteryRunTimeRemaining_seconds{job="snmp-ups"}'';
      unit = "s";
      w = 4;
      thresholds = {
        mode = "absolute";
        steps = [
          { color = "red"; value = null; }
          { color = "yellow"; value = 300; }
          { color = "green"; value = 600; }
        ];
      };
    })
    (stat {
      title = "Battery Temp";
      expr = ''upsAdvBatteryTemperature{job="snmp-ups"}'';
      unit = "celsius";
      w = 4;
      thresholds = okWarnCrit 35 42;
    })
    (timeseries {
      title = "UPS Output Power (W) & Load (%)";
      unit = "watt";
      targets = [
        { expr = ''upsAdvOutputActivePower{job="snmp-ups"}''; legend = "Output Power (W)"; }
        { expr = ''upsAdvOutputLoad{job="snmp-ups"}''; legend = "Output Load (%)"; }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Output Load (%)"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "percent"; }
          ];
        }
      ];
    })
    (timeseries {
      title = "UPS Line & Output Voltage (V) & Battery Temp";
      unit = "volt";
      targets = [
        { expr = ''upsAdvInputLineVoltage{job="snmp-ups"}''; legend = "Input Voltage (V)"; }
        { expr = ''upsAdvOutputVoltage{job="snmp-ups"}''; legend = "Output Voltage (V)"; }
        { expr = ''upsAdvBatteryTemperature{job="snmp-ups"}''; legend = "Battery Temp (°C)"; }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Battery Temp (°C)"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "celsius"; }
          ];
        }
      ];
    })

    (row "Home Switches")
    (timeseries {
      title = "Switch Port Throughput (RX / TX)";
      unit = "bps";
      targets = [
        {
          expr = withPortDesc ''topk(12, rate(ifHCInOctets{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m]) * 8)'';
          legend = "{{instance}} {{port}} RX";
        }
        {
          expr = withPortDesc ''topk(12, rate(ifHCOutOctets{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m]) * 8)'';
          legend = "{{instance}} {{port}} TX";
        }
        {
          expr = ''topk(12, rate(node_ethtool_received_bytes_total{job="openwrt", ${swSel}, device=~"lan.*"}[5m]) * 8 > 0)'';
          legend = "{{instance}} {{device}} RX";
        }
        {
          expr = ''topk(12, rate(node_ethtool_transmitted_bytes_total{job="openwrt", ${swSel}, device=~"lan.*"}[5m]) * 8 > 0)'';
          legend = "{{instance}} {{device}} TX";
        }
      ];
    })
    (timeseries {
      title = "Switch Port Errors & Discards";
      unit = "pps";
      targets = [
        {
          expr = withPortDesc ''(rate(ifInErrors{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m]) + rate(ifOutErrors{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m]) + rate(ifInDiscards{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m]) + rate(ifOutDiscards{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""}[5m])) > 0'';
          legend = "{{instance}} {{port}}";
        }
        {
          expr = ''(rate(node_ethtool_dot1dtpportindiscards{job="openwrt", ${swSel}, device=~"lan.*"}[5m]) + rate(node_ethtool_ifoutdiscards{job="openwrt", ${swSel}, device=~"lan.*"}[5m]) + rate(node_ethtool_received_macdiscards{job="openwrt", ${swSel}, device=~"lan.*"}[5m]) + rate(node_ethtool_transmitted_crcalignerrors{job="openwrt", ${swSel}, device=~"lan.*"}[5m])) > 0'';
          legend = "{{instance}} {{device}}";
        }
      ];
    })
    (table {
      title = "Switch Port Status";
      w = 12;
      h = 9;
      sortBy = [
        { displayName = "Status"; desc = false; }
        { displayName = "Speed"; desc = true; }
      ];
      targets = [
        {
          expr = ''max by (instance, ifName, ifAlias) (ifOperStatus{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""} or label_replace(2 - node_network_carrier{job="openwrt", ${swSel}, device=~"lan.*"}, "ifName", "$1", "device", "(.*)"))'';
        }
        {
          expr = ''max by (instance, ifName, ifAlias) (ifHighSpeed{job=~"snmp-mikrotik|snmp-switch", ${swSel}, ifName!=""} * 1000000 or label_replace(node_network_speed_bytes{job="openwrt", ${swSel}, device=~"lan.*"} * 8, "ifName", "$1", "device", "(.*)"))'';
        }
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; };
            renameByName = {
              instance = "Switch";
              ifName = "Port";
              ifAlias = "Description";
              "Value #A" = "Status";
              "Value #B" = "Speed";
            };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Status"; };
          properties = [
            { id = "mappings"; value = ifOperMappings; }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
        {
          matcher = { id = "byName"; options = "Speed"; };
          properties = [
            { id = "unit"; value = "bps"; }
          ];
        }
      ];
    })
    (timeseries {
      title = "Switch CPU, Memory & Thermals";
      unit = "percent";
      w = 12;
      h = 9;
      targets = [
        {
          expr = ''avg by (instance) (hrProcessorLoad{job="snmp-mikrotik", ${swSel}})'';
          legend = "{{instance}} CPU %";
        }
        {
          expr = ''(1 - avg by (instance) (rate(node_cpu_seconds_total{job="openwrt", ${swSel}, mode="idle"}[5m]))) * 100'';
          legend = "{{instance}} CPU %";
        }
        {
          expr = ''sum by (instance) (hrStorageUsed{job="snmp-mikrotik", ${swSel}, hrStorageDescr="main memory"}) / sum by (instance) (hrStorageSize{job="snmp-mikrotik", ${swSel}, hrStorageDescr="main memory"}) * 100'';
          legend = "{{instance}} RAM %";
        }
        {
          expr = ''(1 - node_memory_MemAvailable_bytes{job="openwrt", ${swSel}} / node_memory_MemTotal_bytes{job="openwrt", ${swSel}}) * 100'';
          legend = "{{instance}} RAM %";
        }
        {
          expr = ''mtxrGaugeValue{job="snmp-mikrotik", ${swSel}, mtxrGaugeName=~".*temp.*"}'';
          legend = "{{instance}} {{mtxrGaugeName}} (°C)";
        }
        {
          expr = ''node_hwmon_temp_celsius{job="openwrt", ${swSel}} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}}'';
          legend = "{{instance}} {{chip_name}} (°C)";
        }
      ];
      overrides = [
        {
          matcher = { id = "byRegexp"; options = "/°C\\)$/"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "celsius"; }
          ];
        }
      ];
    })
    (table {
      title = "SFP / QSFP Optical Diagnostics";
      w = 24;
      h = 7;
      sortBy = [ { displayName = "Temp"; desc = true; } ];
      targets = [
        {
          expr = ''max by (instance, port) (label_replace(mtxrOpticalTemperature{job="snmp-mikrotik", ${swSel}} > 0, "port", "$1", "mtxrOpticalName", "(.*)") or label_replace(node_hwmon_temp_celsius{job="openwrt", ${swSel}} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}, chip_name=~"sfp.*"}, "port", "$1", "chip_name", "(.*)"))'';
        }
        {
          expr = ''max by (instance, port) (label_replace((mtxrOpticalRxPower{job="snmp-mikrotik", ${swSel}} / 1000) and mtxrOpticalTemperature{job="snmp-mikrotik", ${swSel}} > 0, "port", "$1", "mtxrOpticalName", "(.*)") or label_replace((10 * ln((node_hwmon_power_watts{job="openwrt", ${swSel}} > 0) * 1000) / 2.302585092994046) * on(instance, chip, sensor) group_left() node_hwmon_sensor_label{job="openwrt", ${swSel}, label="RX_power"} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}, chip_name=~"sfp.*"}, "port", "$1", "chip_name", "(.*)"))'';
        }
        {
          expr = ''max by (instance, port) (label_replace((mtxrOpticalTxPower{job="snmp-mikrotik", ${swSel}} / 1000) and mtxrOpticalTemperature{job="snmp-mikrotik", ${swSel}} > 0, "port", "$1", "mtxrOpticalName", "(.*)") or label_replace((10 * ln((node_hwmon_power_watts{job="openwrt", ${swSel}} > 0) * 1000) / 2.302585092994046) * on(instance, chip, sensor) group_left() node_hwmon_sensor_label{job="openwrt", ${swSel}, label="TX_power"} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}, chip_name=~"sfp.*"}, "port", "$1", "chip_name", "(.*)"))'';
        }
        {
          expr = ''max by (instance, port) (label_replace(mtxrOpticalRxLoss{job="snmp-mikrotik", ${swSel}} and mtxrOpticalTemperature{job="snmp-mikrotik", ${swSel}} > 0, "port", "$1", "mtxrOpticalName", "(.*)") or label_replace(max by (instance, chip_name) (node_hwmon_alarm{job="openwrt", ${swSel}, type=~"min|lcrit"} * on(instance, chip, sensor) group_left() node_hwmon_sensor_label{job="openwrt", ${swSel}, label="RX_power"} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}, chip_name=~"sfp.*"}), "port", "$1", "chip_name", "(.*)"))'';
        }
        {
          expr = ''max by (instance, port) (label_replace(mtxrOpticalTxFault{job="snmp-mikrotik", ${swSel}} and mtxrOpticalTemperature{job="snmp-mikrotik", ${swSel}} > 0, "port", "$1", "mtxrOpticalName", "(.*)") or label_replace(max by (instance, chip_name) (node_hwmon_alarm{job="openwrt", ${swSel}, type=~"min|max|lcrit|crit"} * on(instance, chip, sensor) group_left() node_hwmon_sensor_label{job="openwrt", ${swSel}, label="TX_power"} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${swSel}, chip_name=~"sfp.*"}), "port", "$1", "chip_name", "(.*)"))'';
        }
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; };
            renameByName = {
              instance = "Switch";
              port = "Port";
              "Value #A" = "Temp";
              "Value #B" = "RX Power";
              "Value #C" = "TX Power";
              "Value #D" = "RX Loss";
              "Value #E" = "TX Fault";
            };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Temp"; };
          properties = [ { id = "unit"; value = "celsius"; } ];
        }
        {
          matcher = { id = "byRegexp"; options = "/Power$/"; };
          properties = [
            { id = "unit"; value = "dBm"; }
            { id = "decimals"; value = 2; }
          ];
        }
        {
          matcher = { id = "byRegexp"; options = "/^(RX Loss|TX Fault)$/"; };
          properties = [
            { id = "mappings"; value = faultMappings; }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
      ];
    })

    (row "Home Wi-Fi APs")
    (stat {
      title = "AP Status";
      expr = ''max by (instance) (up{${apSel}})'';
      legend = "{{instance}}";
      w = 8;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Wi-Fi Clients by AP";
      expr = ''(sum by (instance) (wifi_stations{job="openwrt", ${apSel}}) or (max by (instance) (up{job="openwrt", ${apSel}}) * 0)) or (count by (instance) (mtxrWifiRegistrationAuthorized{job="snmp-mikrotik", ${apSel}} == 1) or (max by (instance) (up{job="snmp-mikrotik", ${apSel}}) * 0))'';
      legend = "{{instance}}";
      w = 8;
    })
    (stat {
      title = "AP Max Temp";
      expr = ''max by (instance) (node_hwmon_temp_celsius{job="openwrt", ${apSel}} or mtxrGaugeValue{job="snmp-mikrotik", ${apSel}, mtxrGaugeName=~".*temp.*"})'';
      legend = "{{instance}}";
      unit = "celsius";
      w = 8;
      thresholds = okWarnCrit 70 85;
    })
    (timeseries {
      title = "Wi-Fi Clients by AP & Radio";
      targets = [
        {
          expr = ''wifi_stations{job="openwrt", ${apSel}} * on(instance, ifname) group_left(ssid, frequency) (wifi_network_quality{job="openwrt", ${apSel}} * 0 + 1)'';
          legend = "{{instance}} {{ssid}} ({{ifname}}, {{frequency}} MHz)";
        }
        {
          expr = ''count by (instance, ifName) (mtxrWifiRegistrationAuthorized{job="snmp-mikrotik", ${apSel}} == 1)'';
          legend = "{{instance}} {{ifName}}";
        }
      ];
    })
    (timeseries {
      title = "AP Thermals & Average Client Signal (dBm)";
      unit = "celsius";
      targets = [
        {
          expr = ''node_hwmon_temp_celsius{job="openwrt", ${apSel}} * on(instance, chip) group_left(chip_name) node_hwmon_chip_names{job="openwrt", ${apSel}}'';
          legend = "{{instance}} {{chip_name}}";
        }
        {
          expr = ''mtxrGaugeValue{job="snmp-mikrotik", ${apSel}, mtxrGaugeName=~".*temp.*"}'';
          legend = "{{instance}} {{mtxrGaugeName}}";
        }
        {
          expr = ''avg by (instance, ifname) (wifi_station_signal_dbm{job="openwrt", ${apSel}})'';
          legend = "{{instance}} {{ifname}} avg dBm";
        }
        {
          expr = ''avg by (instance, ifName) (mtxrWifiRegistrationSignal{job="snmp-mikrotik", ${apSel}})'';
          legend = "{{instance}} {{ifName}} avg dBm";
        }
      ];
      overrides = [
        {
          matcher = { id = "byRegexp"; options = "/dBm$/"; };
          properties = [
            { id = "custom.axisPlacement"; value = "right"; }
            { id = "unit"; value = "dBm"; }
          ];
        }
      ];
    })
    (timeseries {
      title = "AP Interface Throughput";
      unit = "bps";
      targets = [
        {
          expr = ''rate(node_network_receive_bytes_total{job="openwrt", ${apSel}, device=~"eth0|phy.*|br-lan.*"}[5m]) * 8'';
          legend = "{{instance}} {{device}} RX";
        }
        {
          expr = ''rate(node_network_transmit_bytes_total{job="openwrt", ${apSel}, device=~"eth0|phy.*|br-lan.*"}[5m]) * 8'';
          legend = "{{instance}} {{device}} TX";
        }
        {
          expr = ''rate(ifHCInOctets{job="snmp-mikrotik", ${apSel}, ifName=~"ether.*|wifi.*"}[5m]) * 8'';
          legend = "{{instance}} {{ifName}} RX";
        }
        {
          expr = ''rate(ifHCOutOctets{job="snmp-mikrotik", ${apSel}, ifName=~"ether.*|wifi.*"}[5m]) * 8'';
          legend = "{{instance}} {{ifName}} TX";
        }
      ];
    })
    (table {
      title = "Connected Wi-Fi Stations";
      w = 12;
      h = 8;
      sortBy = [ { displayName = "Signal (dBm)"; desc = false; } ];
      targets = [
        {
          expr = ''max by (instance, radio, client_mac) (label_replace(label_replace(wifi_station_signal_dbm{job="openwrt", ${apSel}}, "radio", "$1", "ifname", "(.*)"), "client_mac", "$1", "mac", "(.*)") or label_replace(label_replace(mtxrWifiRegistrationSignal{job="snmp-mikrotik", ${apSel}}, "radio", "$1", "ifName", "(.*)"), "client_mac", "$1", "mtxrWifiRegistrationMacAddress", "(.*)"))'';
        }
      ];
      transformations = [
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; __name__ = true; };
            renameByName = {
              instance = "AP";
              radio = "Radio";
              client_mac = "Client MAC";
              Value = "Signal (dBm)";
            };
          };
        }
      ];
    })
  ];
}
