{ mkDashboard, queryVar, row, stat, timeseries, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-storage-backups";
  title = "Storage & Backups (LVM, SPDK, Borgthin)";
  tags = [ "storage" "lvm" "spdk" "borgthin" ];
  vars = [
    (queryVar { name = "instance"; label = "Box"; query = "label_values(lvm_vg_size_bytes, instance)"; })
  ];
  panels = [
    (row "LVM Volume Groups, Thin Pools & RAID")
    (timeseries {
      title = "Thin Pool Data Usage (%)";
      unit = "percent";
      min = 0;
      max = 100;
      targets = [
        {
          expr = "lvm_thin_pool_data_percent{instance=~\"$instance\"}";
          legend = "{{instance}} {{vg}}/{{lv}}";
        }
      ];
    })
    (timeseries {
      title = "Thin Pool Metadata Usage (%)";
      unit = "percent";
      min = 0;
      max = 100;
      targets = [
        {
          expr = "lvm_thin_pool_metadata_percent{instance=~\"$instance\"}";
          legend = "{{instance}} {{vg}}/{{lv}}";
        }
      ];
    })
    (timeseries {
      title = "Volume Group Free Space";
      unit = "bytes";
      targets = [
        {
          expr = "lvm_vg_free_bytes{instance=~\"$instance\"}";
          legend = "{{instance}} {{vg}} free";
        }
      ];
    })
    (timeseries {
      title = "LVM RAID Sync (%) & Degraded LVs";
      unit = "percent";
      min = 0;
      max = 100;
      targets = [
        {
          expr = "lvm_raid_sync_percent{instance=~\"$instance\"}";
          legend = "{{instance}} {{vg}}/{{lv}} sync%";
        }
        {
          expr = "lvm_lv_healthy{instance=~\"$instance\"} * 100";
          legend = "{{instance}} {{vg}}/{{lv}} healthy";
        }
      ];
    })

    (row "SPDK / NVMe-oF (cellar)")
    (stat {
      title = "SPDK RPC";
      expr = "spdk_rpc_up";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "NVMe Critical Warnings";
      expr = "sum(spdk_nvme_critical_warning) or vector(0)";
      w = 4;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "NVMe Media Errors";
      expr = "sum(spdk_nvme_media_errors_total) or vector(0)";
      w = 4;
      thresholds = okWarnCrit 1 1;
    })
    (stat {
      title = "Max NVMe Temp";
      expr = "max(spdk_nvme_temperature_celsius)";
      unit = "celsius";
      w = 4;
      thresholds = okWarnCrit 60 75;
    })
    (stat {
      title = "Min Available Spare";
      expr = "min(spdk_nvme_available_spare_percent)";
      unit = "percent";
      w = 4;
      thresholds = {
        mode = "absolute";
        steps = [
          { color = "red"; value = null; }
          { color = "yellow"; value = 20; }
          { color = "green"; value = 50; }
        ];
      };
    })
    (stat {
      title = "NVMe-oF Subsystems";
      expr = "count(spdk_nvmf_subsystem_namespaces)";
      w = 4;
    })
    (timeseries {
      title = "SPDK NVMe Temperatures";
      unit = "celsius";
      targets = [
        {
          expr = "spdk_nvme_temperature_celsius";
          legend = "{{controller}} ({{model}})";
        }
      ];
    })
    (timeseries {
      title = "SPDK NVMe Wear & Spare (%)";
      unit = "percent";
      min = 0;
      max = 100;
      targets = [
        {
          expr = "spdk_nvme_percentage_used";
          legend = "{{controller}} used%";
        }
        {
          expr = "spdk_nvme_available_spare_percent";
          legend = "{{controller}} spare%";
        }
      ];
    })
    (timeseries {
      title = "SPDK Bdev Throughput";
      unit = "Bps";
      targets = [
        {
          expr = "rate(spdk_bdev_bytes_read_total[5m])";
          legend = "{{bdev}} read";
        }
        {
          expr = "-rate(spdk_bdev_bytes_written_total[5m])";
          legend = "{{bdev}} write";
        }
      ];
    })
    (timeseries {
      title = "SPDK Bdev IOPS & Queue Depth";
      unit = "iops";
      targets = [
        {
          expr = "rate(spdk_bdev_read_ops_total[5m])";
          legend = "{{bdev}} read IOPS";
        }
        {
          expr = "rate(spdk_bdev_write_ops_total[5m])";
          legend = "{{bdev}} write IOPS";
        }
      ];
    })
    (timeseries {
      title = "SPDK Bdev Average I/O Latency";
      unit = "s";
      targets = [
        {
          expr = "rate(spdk_bdev_read_latency_seconds_total[5m]) / clamp_min(rate(spdk_bdev_read_ops_total[5m]), 1e-9)";
          legend = "{{bdev}} read";
        }
        {
          expr = "rate(spdk_bdev_write_latency_seconds_total[5m]) / clamp_min(rate(spdk_bdev_write_ops_total[5m]), 1e-9)";
          legend = "{{bdev}} write";
        }
      ];
    })
    (timeseries {
      title = "SPDK NVMe Data Written (Total)";
      unit = "bytes";
      targets = [
        {
          expr = "spdk_nvme_data_units_written_total * 500000";
          legend = "{{controller}} ({{serial}})";
        }
      ];
    })

    (row "Borgthin Backups")
    (timeseries {
      title = "Time Since Last Successful Backup";
      unit = "s";
      targets = [
        {
          expr = "time() - borgthin_job_last_success_timestamp_seconds";
          legend = "{{instance}} {{job}}";
        }
      ];
    })
    (timeseries {
      title = "Last Backup Duration & Exit Code";
      unit = "s";
      targets = [
        {
          expr = "borgthin_job_last_duration_seconds";
          legend = "{{instance}} {{job}} duration";
        }
        {
          expr = "borgthin_job_last_exit_code";
          legend = "{{instance}} {{job}} exit";
        }
      ];
    })
  ];
}
