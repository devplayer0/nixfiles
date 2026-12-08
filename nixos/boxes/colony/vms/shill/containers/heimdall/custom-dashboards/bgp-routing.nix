{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-bgp-routing";
  title = "BGP & Routing (AS211024)";
  tags = [ "bgp" "bird" "routing" "as211024" ];
  vars = [
    (queryVar { name = "instance"; label = "Router"; query = "label_values(bird_daemon_up, instance)"; })
  ];
  panels = [
    (row "Routing Overview")
    (stat {
      title = "BGP Sessions Up";
      expr = "count(bird_protocol_up{instance=~\"$instance\", proto=\"BGP\"} == 1)";
      w = 4;
      thresholds = { mode = "absolute"; steps = [ { color = "green"; value = null; } ]; };
    })
    (stat {
      title = "BGP Sessions Down";
      expr = "count(bird_protocol_up{instance=~\"$instance\", proto=\"BGP\"} == 0) or vector(0)";
      w = 4;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "RPKI Sessions Up";
      expr = "count(bird_protocol_up{instance=~\"$instance\", proto=\"RPKI\"} == 1)";
      w = 4;
    })
    (stat {
      title = "Preferred IPv4 Prefixes";
      expr = "sum(bird_protocol_prefix_preferred_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"4\"})";
      w = 4;
    })
    (stat {
      title = "Preferred IPv6 Prefixes";
      expr = "sum(bird_protocol_prefix_preferred_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"6\"})";
      w = 4;
    })
    (stat {
      title = "Filtered Prefixes";
      expr = "sum(bird_protocol_prefix_filter_count{instance=~\"$instance\", proto=\"BGP\"}) or vector(0)";
      w = 4;
    })

    (row "BGP & RPKI Sessions")
    (table {
      title = "Sessions: State, Uptime & Prefix Counts";
      w = 24;
      h = 10;
      sortBy = [ { displayName = "Imported"; desc = true; } ];
      targets = [
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_up{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_uptime{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_prefix_import_count{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_prefix_preferred_count{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_prefix_export_count{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
        { expr = "max by (instance, name, proto, ip_version) (bird_protocol_prefix_filter_count{instance=~\"$instance\", proto=~\"BGP|RPKI\"})"; }
      ];
      transformations = [
        { id = "merge"; options = { }; }
        {
          id = "organize";
          options = {
            excludeByName = { Time = true; };
            renameByName = {
              instance = "Router";
              name = "Session";
              proto = "Proto";
              ip_version = "IP";
              "Value #A" = "Up";
              "Value #B" = "Uptime";
              "Value #C" = "Imported";
              "Value #D" = "Preferred";
              "Value #E" = "Exported";
              "Value #F" = "Filtered";
            };
          };
        }
      ];
      overrides = [
        {
          matcher = { id = "byName"; options = "Up"; };
          properties = [
            { id = "mappings"; value = upDownMappings; }
            { id = "custom.cellOptions"; value = { type = "color-background"; }; }
          ];
        }
        {
          matcher = { id = "byName"; options = "Uptime"; };
          properties = [
            { id = "unit"; value = "s"; }
          ];
        }
      ];
    })

    (row "Best-Path Selection (Preferred vs Imported)")
    (timeseries {
      title = "IPv4 Preferred & Imported Prefixes by Peer";
      targets = [
        {
          expr = "bird_protocol_prefix_preferred_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"4\"}";
          legend = "{{instance}} {{name}} pref";
        }
        {
          expr = "bird_protocol_prefix_import_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"4\"}";
          legend = "{{instance}} {{name}} imp";
        }
      ];
    })
    (timeseries {
      title = "IPv6 Preferred & Imported Prefixes by Peer";
      targets = [
        {
          expr = "bird_protocol_prefix_preferred_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"6\"}";
          legend = "{{instance}} {{name}} pref";
        }
        {
          expr = "bird_protocol_prefix_import_count{instance=~\"$instance\", proto=\"BGP\", ip_version=\"6\"}";
          legend = "{{instance}} {{name}} imp";
        }
      ];
    })

    (row "Route Churn & Policy Filtering")
    (timeseries {
      title = "Import Route Updates & Withdrawals / sec";
      unit = "ops";
      targets = [
        {
          expr = "sum by (instance, name, ip_version) (rate(bird_protocol_changes_update_import_receive_count{instance=~\"$instance\", proto=\"BGP\"}[5m]))";
          legend = "{{instance}} {{name}} v{{ip_version}} upd";
        }
        {
          expr = "sum by (instance, name, ip_version) (rate(bird_protocol_changes_withdraw_import_receive_count{instance=~\"$instance\", proto=\"BGP\"}[5m]))";
          legend = "{{instance}} {{name}} v{{ip_version}} wdr";
        }
      ];
    })
    (timeseries {
      title = "Filtered & Rejected Import Updates / sec";
      unit = "ops";
      targets = [
        {
          expr = "sum by (instance, name, ip_version) (rate(bird_protocol_changes_update_import_filter_count{instance=~\"$instance\", proto=\"BGP\"}[5m]))";
          legend = "{{instance}} {{name}} v{{ip_version}} filtered";
        }
        {
          expr = "sum by (instance, name, ip_version) (rate(bird_protocol_changes_update_import_reject_count{instance=~\"$instance\", proto=\"BGP\"}[5m]))";
          legend = "{{instance}} {{name}} v{{ip_version}} rejected";
        }
      ];
    })
    (timeseries {
      title = "Exported Prefixes by Peer (excl. bgptools)";
      targets = [
        {
          expr = "bird_protocol_prefix_export_count{instance=~\"$instance\", proto=\"BGP\", name!=\"bgptools\"}";
          legend = "{{instance}} {{name}} v{{ip_version}}";
        }
      ];
    })
    (timeseries {
      title = "Filtered Prefixes Held by Peer";
      targets = [
        {
          expr = "bird_protocol_prefix_filter_count{instance=~\"$instance\", proto=\"BGP\"}";
          legend = "{{instance}} {{name}} v{{ip_version}}";
        }
      ];
    })
  ];
}
