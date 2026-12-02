{ pkgs }:
let
  fetchDashboard = { name, id, revision, hash }: {
    inherit name;
    path = pkgs.fetchurl {
      url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString revision}/download";
      inherit hash;
    };
  };

  dashboards = [
    (fetchDashboard {
      name = "node-exporter-full.json";
      id = 1860;
      revision = 46;
      hash = "sha256-5Y3cXcU11MkB+U2pZIvD49Wue2946Y4YW86LKJlhzqM=";
    })
    (fetchDashboard {
      name = "victoriametrics-single-node.json";
      id = 10229;
      revision = 62;
      hash = "sha256-JM6yha2ypGDhMD99vsuH37tYlO3f5jqDIQwztrsUTDA=";
    })
    (fetchDashboard {
      name = "victoriametrics-vmagent.json";
      id = 12683;
      revision = 44;
      hash = "sha256-UKfH5GRGY6OMhgfRtHL9pydhRyOg+vgYPwTkkoF32WY=";
    })
  ];
in
pkgs.linkFarm "heimdall-grafana-dashboards" dashboards
