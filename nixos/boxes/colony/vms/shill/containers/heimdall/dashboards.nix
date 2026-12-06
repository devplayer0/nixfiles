{ pkgs }:
let
  fetchDashboard = { name, id, revision, hash }:
    let
      raw = pkgs.fetchurl {
        url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString revision}/download";
        inherit hash;
      };
    in
    {
      inherit name;
      # Grafana's file provisioner does not substitute Grafana.com `${DS_*}` import placeholders.
      path = pkgs.runCommand name { } ''
        ${pkgs.gnused}/bin/sed -E \
          -e 's/"datasource":[[:space:]]*"\$\{DS_[A-Z0-9_]+\}"/"datasource": {"type": "prometheus", "uid": "victoriametrics"}/g' \
          -e 's/\$\{DS_[A-Z0-9_]+\}/victoriametrics/g' \
          ${raw} > "$out"
      '';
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
    (fetchDashboard {
      name = "postgresql.json";
      id = 9628;
      revision = 8;
      hash = "sha256-UhusNAZbyt7fJV/DhFUK4FKOmnTpG0R15YO2r+nDnMc=";
    })
    (fetchDashboard {
      name = "nginx-vts.json";
      id = 20043;
      revision = 1;
      hash = "sha256-j3ILtMkHHYaloISpDfnfXoXiRzgDAV7r4AB5M3bReeQ=";
    })
    (fetchDashboard {
      name = "synapse.json";
      id = 10046;
      revision = 1;
      hash = "sha256-Gg88QD5DtjlzZX+5IBvyGANWWWpgI5RY0Yb+QuVoPrc=";
    })
    (fetchDashboard {
      name = "podman.json";
      id = 17639;
      revision = 1;
      hash = "sha256-6GMhl5OJ4EqR4Jmdq1SdD2Srsdzz6Jclo8YIQjZU90g=";
    })
    (fetchDashboard {
      name = "gitea.json";
      id = 17802;
      revision = 3;
      hash = "sha256-qZTa0R7JpVsGALw9mlRK5Y5WcII+B5u5qqjJOlwe9CE=";
    })
    (fetchDashboard {
      name = "blackbox-exporter.json";
      id = 7587;
      revision = 3;
      hash = "sha256-zkA7uHjiLdJQd1t6qFIZE+YgF0EXfKlU+npPsd2Jj6w=";
    })
    (fetchDashboard {
      name = "wireguard.json";
      id = 13942;
      revision = 1;
      hash = "sha256-hPRRP5ugArJEWCZ3gVBUo5z1rGYwEQiP1pdzq8Z5v5o=";
    })
    (fetchDashboard {
      name = "kea-dhcp.json";
      id = 12688;
      revision = 4;
      hash = "sha256-/Uj5iqv1rAMYts+i2ELNsZeCc6J6cGqcnUWLFLryCOc=";
    })
    (fetchDashboard {
      name = "powerdns-auth.json";
      id = 20445;
      revision = 3;
      hash = "sha256-29DbfcClJ+RrtH8tzRwCdaWE4sdTt8Zk+KrNKoOl1v8=";
    })
    (fetchDashboard {
      name = "powerdns-recursor.json";
      id = 12404;
      revision = 3;
      hash = "sha256-Q2CLcKkHD5A0jpoBNm+S6S0bhcukZ1Ffy3jxSDaD1uk=";
    })
    (fetchDashboard {
      name = "bird.json";
      id = 5259;
      revision = 1;
      hash = "sha256-dPW2GFCtH5PAFQwyoMqCkn8a9VII8vy51OSl8ZG+4o8=";
    })
    (fetchDashboard {
      name = "smartctl.json";
      id = 22604;
      revision = 4;
      hash = "sha256-ah36BdFIcaprUz39hRzuYVzfp3diEBckmalMaOls5kY=";
    })
    (fetchDashboard {
      name = "ipmi.json";
      id = 15765;
      revision = 2;
      hash = "sha256-yAu2CrFbuThQ4gkwTSoYoVbIYJqB/DD/inYBWajV9sc=";
    })
  ];
in
pkgs.linkFarm "heimdall-grafana-dashboards" dashboards
