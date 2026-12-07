{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-postgresql";
  title = "PostgreSQL";
  tags = [ "postgres" "database" ];
  vars = [
    (queryVar { name = "instance"; label = "Box"; query = "label_values(pg_up, instance)"; })
    (queryVar { name = "datname"; label = "Database"; query = "label_values(pg_database_size_bytes{instance=~\"$instance\"}, datname)"; })
  ];
  panels = [
    (row "Overview")
    (stat {
      title = "PostgreSQL Up";
      expr = "min(pg_up{instance=~\"$instance\"})";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat {
      title = "Total DB Size";
      expr = "sum(pg_database_size_bytes{instance=~\"$instance\", datname=~\"$datname\"})";
      unit = "bytes";
      w = 5;
    })
    (stat {
      title = "Active Connections";
      expr = "sum(pg_stat_database_numbackends{instance=~\"$instance\", datname=~\"$datname\"})";
      w = 5;
    })
    (stat {
      title = "Cache Hit Ratio";
      expr = "sum(rate(pg_stat_database_blks_hit{instance=~\"$instance\", datname=~\"$datname\"}[5m])) / clamp_min(sum(rate(pg_stat_database_blks_hit{instance=~\"$instance\", datname=~\"$datname\"}[5m]) + rate(pg_stat_database_blks_read{instance=~\"$instance\", datname=~\"$datname\"}[5m])), 1e-9) * 100";
      unit = "percent";
      w = 5;
    })
    (stat {
      title = "WAL Size";
      expr = "sum(pg_wal_size_bytes{instance=~\"$instance\"})";
      unit = "bytes";
      w = 5;
    })

    (row "Activity & Throughput")
    (timeseries {
      title = "Transactions / sec (Commit vs Rollback)";
      unit = "ops";
      targets = [
        {
          expr = "sum by (datname) (rate(pg_stat_database_xact_commit{instance=~\"$instance\", datname=~\"$datname\"}[5m]))";
          legend = "{{datname}} commit";
        }
        {
          expr = "sum by (datname) (rate(pg_stat_database_xact_rollback{instance=~\"$instance\", datname=~\"$datname\"}[5m]))";
          legend = "{{datname}} rollback";
        }
      ];
    })
    (timeseries {
      title = "Connections by Database";
      targets = [
        {
          expr = "pg_stat_database_numbackends{instance=~\"$instance\", datname=~\"$datname\"}";
          legend = "{{datname}}";
        }
      ];
    })
    (timeseries {
      title = "Tuple Operations / sec";
      unit = "ops";
      targets = [
        { expr = "sum(rate(pg_stat_database_tup_fetched{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "fetched"; }
        { expr = "sum(rate(pg_stat_database_tup_inserted{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "inserted"; }
        { expr = "sum(rate(pg_stat_database_tup_updated{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "updated"; }
        { expr = "sum(rate(pg_stat_database_tup_deleted{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "deleted"; }
      ];
    })
    (timeseries {
      title = "Database Sizes";
      unit = "bytes";
      targets = [
        {
          expr = "pg_database_size_bytes{instance=~\"$instance\", datname=~\"$datname\"}";
          legend = "{{datname}}";
        }
      ];
    })
    (timeseries {
      title = "Locks by Mode";
      targets = [
        {
          expr = "sum by (mode) (pg_locks_count{instance=~\"$instance\", datname=~\"$datname\"}) > 0";
          legend = "{{mode}}";
        }
      ];
    })
    (timeseries {
      title = "Deadlocks, Conflicts & Temp Bytes";
      targets = [
        { expr = "sum(rate(pg_stat_database_deadlocks{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "deadlocks/s"; }
        { expr = "sum(rate(pg_stat_database_conflicts{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "conflicts/s"; }
        { expr = "sum(rate(pg_stat_database_temp_files{instance=~\"$instance\", datname=~\"$datname\"}[5m]))"; legend = "temp files/s"; }
      ];
    })
  ];
}
