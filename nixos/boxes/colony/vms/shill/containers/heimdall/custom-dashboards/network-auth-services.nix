{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-network-auth-services";
  title = "Network & Auth Services (Pocket ID, Anubis, oauth2-proxy, Headscale, Paseo)";
  tags = [ "pocket-id" "anubis" "oauth2-proxy" "headscale" "paseo" ];
  panels = [
    (row "Pocket ID (middleman)")
    (stat {
      title = "Pocket ID Up";
      expr = "up{job=\"pocket-id\"}";
      w = 6;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "HTTP Requests / min";
      expr = "sum(rate(http_server_request_duration_seconds_count{job=\"pocket-id\"}[5m])) * 60 or vector(0)";
      w = 6;
    })
    (stat {
      title = "DB Connections Open";
      expr = "go_sql_connections_open{job=\"pocket-id\"}";
      w = 6;
    })
    (stat {
      title = "DB Connections In Use";
      expr = "go_sql_connections_in_use{job=\"pocket-id\"}";
      w = 6;
    })
    (timeseries {
      title = "Pocket ID HTTP Requests by Status (/min)";
      targets = [
        {
          expr = "sum by (http_response_status_code) (rate(http_server_request_duration_seconds_count{job=\"pocket-id\"}[5m])) * 60";
          legend = "HTTP {{http_response_status_code}}";
        }
      ];
    })
    (timeseries {
      title = "Pocket ID Request Latency (p50 / p95)";
      unit = "s";
      targets = [
        {
          expr = "histogram_quantile(0.50, sum by (le) (rate(http_server_request_duration_seconds_bucket{job=\"pocket-id\"}[5m])))";
          legend = "p50";
        }
        {
          expr = "histogram_quantile(0.95, sum by (le) (rate(http_server_request_duration_seconds_bucket{job=\"pocket-id\"}[5m])))";
          legend = "p95";
        }
      ];
    })

    (row "Anubis Bot Protection (middleman & git)")
    (stat {
      title = "Anubis Instances Up";
      expr = "count(up{job=\"anubis\"} == 1)";
      w = 6;
    })
    (stat {
      title = "Challenges Issued / min";
      expr = "sum(rate(anubis_challenges_issued[5m])) * 60 or vector(0)";
      w = 6;
    })
    (stat {
      title = "Challenges Validated / min";
      expr = "sum(rate(anubis_challenges_validated[5m])) * 60 or vector(0)";
      w = 6;
    })
    (stat {
      title = "Requests Denied / min";
      expr = "sum(rate(anubis_policy_results{action=\"DENY\"}[5m])) * 60 or vector(0)";
      w = 6;
    })
    (timeseries {
      title = "Anubis Policy Decisions by Action (/min)";
      targets = [
        {
          expr = "sum by (action) (rate(anubis_policy_results[5m])) * 60";
          legend = "{{action}}";
        }
      ];
    })
    (timeseries {
      title = "Anubis Traffic by Protected Vhost (/min)";
      targets = [
        {
          expr = "sum by (anubis_instance) (rate(anubis_policy_results[5m])) * 60";
          legend = "{{anubis_instance}}";
        }
      ];
    })
    (timeseries {
      title = "Anubis Challenges Issued vs Validated vs Failed (/min)";
      targets = [
        { expr = "sum(rate(anubis_challenges_issued[5m])) * 60"; legend = "issued"; }
        { expr = "sum(rate(anubis_challenges_validated[5m])) * 60"; legend = "validated"; }
        { expr = "sum(rate(anubis_failed_validations[5m])) * 60 or vector(0)"; legend = "failed"; }
      ];
    })
    (timeseries {
      title = "Anubis Top Triggered Rules (/min)";
      targets = [
        {
          expr = "topk(10, sum by (rule, action) (rate(anubis_policy_results[5m])) * 60)";
          legend = "{{action}}: {{rule}}";
        }
      ];
    })

    (row "oauth2-proxy (middleman & doorman)")
    (stat {
      title = "oauth2-proxy Up";
      expr = "up{job=\"oauth2-proxy\"}";
      legend = "{{instance}}";
      w = 6;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Resident Memory";
      expr = "process_resident_memory_bytes{job=\"oauth2-proxy\"}";
      legend = "{{instance}}";
      unit = "bytes";
      w = 6;
    })
    (stat {
      title = "Open FDs";
      expr = "process_open_fds{job=\"oauth2-proxy\"}";
      legend = "{{instance}}";
      w = 6;
    })
    (stat {
      title = "CPU Usage";
      expr = "rate(process_cpu_seconds_total{job=\"oauth2-proxy\"}[5m])";
      legend = "{{instance}}";
      unit = "percentunit";
      w = 6;
    })

    (row "Headscale (britway)")
    (stat {
      title = "Headscale Up";
      expr = "up{job=\"headscale\"}";
      w = 6;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat { title = "Nodes in NodeStore"; expr = "headscale_nodestore_nodes{job=\"headscale\"}"; w = 6; })
    (stat { title = "HTTP Requests Inflight"; expr = "sum(http_requests_inflight{job=\"headscale\"})"; w = 6; })
    (stat {
      title = "Mapper Changes Dropped";
      expr = "sum(headscale_mapper_changes_dropped_total{job=\"headscale\"}) or vector(0)";
      w = 6;
      thresholds = okWarnCrit 1 10;
    })
    (timeseries {
      title = "Headscale Map Responses / sec";
      unit = "ops";
      targets = [
        { expr = "sum(rate(headscale_mapresponse_generated_total{job=\"headscale\"}[5m]))"; legend = "generated"; }
        { expr = "sum(rate(headscale_mapresponse_sent_total{job=\"headscale\"}[5m]))"; legend = "sent"; }
        { expr = "sum(rate(headscale_mapresponse_endpoint_updates_total{job=\"headscale\"}[5m]))"; legend = "endpoint updates"; }
      ];
    })
    (timeseries {
      title = "Headscale HTTP Requests / sec";
      unit = "reqps";
      targets = [
        { expr = "sum by (status) (rate(http_requests_total{job=\"headscale\"}[5m]))"; legend = "HTTP {{status}}"; }
      ];
    })

    (row "Paseo Relay (doorman)")
    (stat {
      title = "Relay Ready";
      expr = "paseo_relay_ready{job=\"paseo-relay\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat { title = "Active Sessions"; expr = "paseo_relay_active_sessions{job=\"paseo-relay\"}"; w = 5; })
    (stat { title = "Active WebSockets"; expr = "paseo_relay_active_websockets{job=\"paseo-relay\"}"; w = 5; })
    (stat {
      title = "Backpressured Sources";
      expr = "paseo_relay_backpressured_sources{job=\"paseo-relay\"}";
      w = 5;
      thresholds = okWarnCrit 1 5;
    })
    (stat {
      title = "BEAM Total Memory";
      expr = "paseo_relay_beam_total_memory_bytes{job=\"paseo-relay\"}";
      unit = "bytes";
      w = 5;
    })
    (timeseries {
      title = "Paseo Relay Bytes & Frames Forwarded";
      unit = "Bps";
      targets = [
        { expr = "rate(paseo_relay_bytes_forwarded_total{job=\"paseo-relay\"}[5m])"; legend = "bytes/s"; }
      ];
    })
    (timeseries {
      title = "Paseo Relay Handshakes, Rejections & Timeouts";
      unit = "ops";
      targets = [
        { expr = "rate(paseo_relay_handshake_accepted_total{job=\"paseo-relay\"}[5m])"; legend = "handshakes accepted"; }
        { expr = "rate(paseo_relay_handshake_rejected_total{job=\"paseo-relay\"}[5m])"; legend = "handshakes rejected"; }
        { expr = "rate(paseo_relay_connection_rejections_total{job=\"paseo-relay\"}[5m])"; legend = "conn rejections"; }
        { expr = "rate(paseo_relay_delivery_timeouts_total{job=\"paseo-relay\"}[5m])"; legend = "delivery timeouts"; }
      ];
    })
    (timeseries {
      title = "Paseo Relay Delivery Latency (p50 / p95)";
      unit = "s";
      targets = [
        {
          expr = "histogram_quantile(0.50, sum by (le) (rate(paseo_relay_delivery_wait_seconds_bucket{job=\"paseo-relay\"}[5m])))";
          legend = "p50";
        }
        {
          expr = "histogram_quantile(0.95, sum by (le) (rate(paseo_relay_delivery_wait_seconds_bucket{job=\"paseo-relay\"}[5m])))";
          legend = "p95";
        }
      ];
    })
    (timeseries {
      title = "Paseo Relay BEAM Memory";
      unit = "bytes";
      targets = [
        { expr = "paseo_relay_beam_total_memory_bytes{job=\"paseo-relay\"}"; legend = "total"; }
        { expr = "paseo_relay_beam_process_memory_bytes{job=\"paseo-relay\"}"; legend = "processes"; }
        { expr = "paseo_relay_beam_binary_memory_bytes{job=\"paseo-relay\"}"; legend = "binary"; }
        { expr = "paseo_relay_beam_ets_memory_bytes{job=\"paseo-relay\"}"; legend = "ETS"; }
      ];
    })
  ];
}
