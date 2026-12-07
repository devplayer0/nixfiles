{ mkDashboard, queryVar, row, stat, timeseries, table, upDownMappings, upDownThresholds, okWarnCrit, ... }:
mkDashboard {
  uid = "nixfiles-nginx-vts";
  title = "Nginx VTS";
  tags = [ "nginx" "http" ];
  vars = [
    (queryVar { name = "instance"; label = "Box"; query = "label_values(nginx_vts_info, instance)"; })
    (queryVar { name = "host"; label = "Vhost"; query = "label_values(nginx_vts_server_requests_total{instance=~\"$instance\", host!=\"*\"}, host)"; })
  ];
  panels = [
    (row "Overview")
    (stat {
      title = "Total Request Rate";
      expr = "sum(rate(nginx_vts_server_requests_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\"}[5m]))";
      unit = "reqps";
      w = 6;
    })
    (stat {
      title = "5xx Error Rate";
      expr = "sum(rate(nginx_vts_server_requests_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\", code=\"5xx\"}[5m])) or vector(0)";
      unit = "reqps";
      w = 6;
      thresholds = okWarnCrit 0.1 1;
    })
    (stat {
      title = "Active Connections";
      expr = "sum(nginx_vts_main_connections{instance=~\"$instance\", status=\"active\"})";
      w = 6;
    })
    (stat {
      title = "Total Bandwidth";
      expr = "sum(rate(nginx_vts_server_bytes_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\"}[5m]))";
      unit = "Bps";
      w = 6;
    })

    (row "Traffic & Latency")
    (timeseries {
      title = "Requests / sec by Status Code";
      unit = "reqps";
      targets = [
        {
          expr = "sum by (code) (rate(nginx_vts_server_requests_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\"}[5m]))";
          legend = "{{code}}";
        }
      ];
    })
    (timeseries {
      title = "Requests / sec by Vhost";
      unit = "reqps";
      targets = [
        {
          expr = "topk(12, sum by (instance, host) (rate(nginx_vts_server_requests_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\"}[5m])))";
          legend = "{{instance}} {{host}}";
        }
      ];
    })
    (timeseries {
      title = "Traffic In / Out by Box";
      unit = "Bps";
      targets = [
        {
          expr = "sum by (instance) (rate(nginx_vts_server_bytes_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\", direction=\"in\"}[5m]))";
          legend = "{{instance}} in";
        }
        {
          expr = "-sum by (instance) (rate(nginx_vts_server_bytes_total{instance=~\"$instance\", host=~\"$host\", host!=\"*\", direction=\"out\"}[5m]))";
          legend = "{{instance}} out";
        }
      ];
    })
    (timeseries {
      title = "Average Request Latency by Vhost";
      unit = "s";
      targets = [
        {
          expr = "topk(10, avg by (instance, host) (nginx_vts_server_request_seconds{instance=~\"$instance\", host=~\"$host\", host!=\"*\"} > 0))";
          legend = "{{instance}} {{host}}";
        }
      ];
    })

    (row "Connections & Upstreams")
    (timeseries {
      title = "Connections by State";
      targets = [
        {
          expr = "sum by (instance, status) (nginx_vts_main_connections{instance=~\"$instance\", status=~\"active|reading|writing|waiting\"})";
          legend = "{{instance}} {{status}}";
        }
      ];
    })
    (timeseries {
      title = "Upstream Response Latency";
      unit = "s";
      targets = [
        {
          expr = "avg by (instance, upstream) (nginx_vts_upstream_response_seconds{instance=~\"$instance\"} > 0)";
          legend = "{{instance}} {{upstream}}";
        }
      ];
    })
  ];
}
