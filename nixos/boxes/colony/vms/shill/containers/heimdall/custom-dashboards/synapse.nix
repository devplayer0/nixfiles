{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-synapse";
  title = "Matrix Synapse";
  tags = [ "matrix" "synapse" ];
  panels = [
    (row "Overview")
    (stat {
      title = "Synapse Up";
      expr = "up{job=\"synapse\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Daily Active Users";
      expr = "synapse_admin_daily_active_users{job=\"synapse\"}";
      w = 5;
    })
    (stat {
      title = "In-Flight HTTP Requests";
      expr = "sum(synapse_http_server_in_flight_requests_count{job=\"synapse\"})";
      w = 5;
    })
    (stat {
      title = "Pending Federation Destinations";
      expr = "synapse_federation_transaction_queue_pending_destinations{job=\"synapse\"}";
      w = 5;
    })
    (stat {
      title = "Resident Memory";
      expr = "process_resident_memory_bytes{job=\"synapse\"}";
      unit = "bytes";
      w = 5;
    })

    (row "HTTP & Federation")
    (timeseries {
      title = "HTTP Responses / sec by Servlet";
      unit = "reqps";
      targets = [
        {
          expr = "topk(10, sum by (servlet) (rate(synapse_http_server_response_count_total{job=\"synapse\"}[5m])))";
          legend = "{{servlet}}";
        }
      ];
    })
    (timeseries {
      title = "Federation PDUs & EDUs / sec";
      unit = "ops";
      targets = [
        { expr = "rate(synapse_federation_server_received_pdus_total{job=\"synapse\"}[5m])"; legend = "received PDUs"; }
        { expr = "rate(synapse_federation_server_received_edus_total{job=\"synapse\"}[5m])"; legend = "received EDUs"; }
        { expr = "rate(synapse_federation_client_sent_transactions_total{job=\"synapse\"}[5m])"; legend = "sent txns"; }
        { expr = "rate(synapse_federation_client_sent_edus_total{job=\"synapse\"}[5m])"; legend = "sent EDUs"; }
      ];
    })
    (timeseries {
      title = "Federation Queue Depth";
      targets = [
        { expr = "synapse_federation_transaction_queue_pending_pdus{job=\"synapse\"}"; legend = "pending PDUs"; }
        { expr = "synapse_federation_transaction_queue_pending_edus{job=\"synapse\"}"; legend = "pending EDUs"; }
        { expr = "synapse_federation_transaction_queue_pending_destinations{job=\"synapse\"}"; legend = "pending destinations"; }
      ];
    })
    (timeseries {
      title = "Database Query Latency (p50 / p95)";
      unit = "s";
      targets = [
        {
          expr = "histogram_quantile(0.50, sum by (le) (rate(synapse_storage_query_time_bucket{job=\"synapse\"}[5m])))";
          legend = "p50";
        }
        {
          expr = "histogram_quantile(0.95, sum by (le) (rate(synapse_storage_query_time_bucket{job=\"synapse\"}[5m])))";
          legend = "p95";
        }
      ];
    })

    (row "Resources & Caches")
    (timeseries {
      title = "CPU Usage";
      unit = "percentunit";
      targets = [
        { expr = "rate(process_cpu_seconds_total{job=\"synapse\"}[5m])"; legend = "total CPU"; }
        { expr = "rate(process_cpu_user_seconds_total{job=\"synapse\"}[5m])"; legend = "user"; }
        { expr = "rate(process_cpu_system_seconds_total{job=\"synapse\"}[5m])"; legend = "system"; }
      ];
    })
    (timeseries {
      title = "Memory Usage (RSS & jemalloc)";
      unit = "bytes";
      targets = [
        { expr = "process_resident_memory_bytes{job=\"synapse\"}"; legend = "RSS"; }
        { expr = "jemalloc_stats_app_memory_bytes{job=\"synapse\"}"; legend = "jemalloc app"; }
      ];
    })
  ];
}
