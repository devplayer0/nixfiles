{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-garage";
  title = "Garage S3";
  tags = [ "garage" "s3" "storage" ];
  panels = [
    (row "Cluster & Disk Health")
    (stat {
      title = "Cluster Healthy";
      expr = "cluster_healthy{job=\"garage\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Cluster Available";
      expr = "cluster_available{job=\"garage\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Partitions All OK";
      expr = "cluster_partitions_all_ok{job=\"garage\"}";
      w = 4;
    })
    (stat {
      title = "Resync Errored Blocks";
      expr = "block_resync_errored_blocks{job=\"garage\"}";
      w = 4;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Disk Available";
      expr = "sum(garage_local_disk_avail{job=\"garage\"})";
      unit = "bytes";
      w = 4;
    })
    (stat {
      title = "Disk Total";
      expr = "sum(garage_local_disk_total{job=\"garage\"})";
      unit = "bytes";
      w = 4;
    })

    (row "S3 & Block I/O")
    (timeseries {
      title = "S3 API Requests & Errors / sec";
      unit = "reqps";
      targets = [
        { expr = "sum by (api_endpoint) (rate(api_s3_request_counter{job=\"garage\"}[5m]))"; legend = "{{api_endpoint}}"; }
        { expr = "sum(rate(api_s3_error_counter{job=\"garage\"}[5m]))"; legend = "S3 errors"; }
      ];
    })
    (timeseries {
      title = "S3 API Latency (p50 / p95)";
      unit = "s";
      targets = [
        {
          expr = "histogram_quantile(0.50, sum by (le) (rate(api_s3_request_duration_bucket{job=\"garage\"}[5m])))";
          legend = "p50";
        }
        {
          expr = "histogram_quantile(0.95, sum by (le) (rate(api_s3_request_duration_bucket{job=\"garage\"}[5m])))";
          legend = "p95";
        }
      ];
    })
    (timeseries {
      title = "Block Storage Throughput";
      unit = "Bps";
      targets = [
        { expr = "rate(block_bytes_read{job=\"garage\"}[5m])"; legend = "read"; }
        { expr = "-rate(block_bytes_written{job=\"garage\"}[5m])"; legend = "write"; }
      ];
    })
    (timeseries {
      title = "Resync & GC Queues";
      targets = [
        { expr = "block_resync_queue_length{job=\"garage\"}"; legend = "block resync queue"; }
        { expr = "table_gc_todo_queue_length{job=\"garage\"}"; legend = "table GC queue"; }
        { expr = "table_merkle_updater_todo_queue_length{job=\"garage\"}"; legend = "merkle updater queue"; }
      ];
    })
  ];
}
