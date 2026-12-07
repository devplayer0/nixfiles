{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-gitea";
  title = "Gitea";
  tags = [ "gitea" "git" ];
  panels = [
    (row "Overview")
    (stat {
      title = "Gitea Up";
      expr = "up{job=\"gitea\"}";
      w = 4;
      mappings = upDownMappings;
      thresholds = upDownThresholds;
    })
    (stat { title = "Repositories"; expr = "gitea_repositories{job=\"gitea\"}"; w = 4; })
    (stat { title = "Users"; expr = "gitea_users{job=\"gitea\"}"; w = 4; })
    (stat { title = "Open Issues"; expr = "gitea_issues_open{job=\"gitea\"}"; w = 4; })
    (stat { title = "Closed Issues"; expr = "gitea_issues_closed{job=\"gitea\"}"; w = 4; })
    (stat { title = "Releases"; expr = "gitea_releases{job=\"gitea\"}"; w = 4; })

    (row "Runtime & Activity")
    (timeseries {
      title = "CPU Usage";
      unit = "percentunit";
      targets = [
        { expr = "rate(process_cpu_seconds_total{job=\"gitea\"}[5m])"; legend = "CPU"; }
      ];
    })
    (timeseries {
      title = "Memory (RSS & Go Heap)";
      unit = "bytes";
      targets = [
        { expr = "process_resident_memory_bytes{job=\"gitea\"}"; legend = "RSS"; }
        { expr = "go_memstats_alloc_bytes{job=\"gitea\"}"; legend = "Go alloc"; }
      ];
    })
    (timeseries {
      title = "Goroutines & Open FDs";
      targets = [
        { expr = "go_goroutines{job=\"gitea\"}"; legend = "goroutines"; }
        { expr = "process_open_fds{job=\"gitea\"}"; legend = "open FDs"; }
      ];
    })
    (timeseries {
      title = "Issues, Comments & Webhooks";
      targets = [
        { expr = "gitea_issues_open{job=\"gitea\"}"; legend = "open issues"; }
        { expr = "gitea_comments{job=\"gitea\"}"; legend = "comments"; }
        { expr = "gitea_webhooks{job=\"gitea\"}"; legend = "webhooks"; }
        { expr = "gitea_hooktasks{job=\"gitea\"}"; legend = "hook tasks"; }
      ];
    })
  ];
}
