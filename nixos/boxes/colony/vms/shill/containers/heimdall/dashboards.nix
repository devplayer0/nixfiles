{ pkgs }:
let
  inherit (pkgs.lib) optionalString;

  patchDashboard = pkgs.writers.writePython3 "patch-dashboard" { }
    (builtins.readFile ./patch-dashboard.py);

  fetchDashboard = { name, id, revision, hash, patch ? null }:
    let
      raw = pkgs.fetchurl {
        url = "https://grafana.com/api/dashboards/${toString id}/revisions/${toString revision}/download";
        inherit hash;
      };
      patchArg = optionalString (patch != null)
        "--patch ${pkgs.writeText "${name}-patch.py" patch}";
    in
    {
      inherit name;
      path = pkgs.runCommand name { } ''
        ${patchDashboard} ${patchArg} ${name} ${raw} "$out"
      '';
    };

  upstreamDashboards = [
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
      # Nixpkgs builds VictoriaMetrics with a bare semver `version` label rather than
      # `victoria-metrics-*`.
      patch = ''
        def patch(data, map_strings):
            return map_strings(
                data,
                lambda s: s.replace('version=~"victoria-metrics-.*"', 'job="victoria-metrics"'),
            )
      '';
    })
    (fetchDashboard {
      name = "victoriametrics-vmagent.json";
      id = 12683;
      revision = 44;
      hash = "sha256-UKfH5GRGY6OMhgfRtHL9pydhRyOg+vgYPwTkkoF32WY=";
      # Nixpkgs builds vmagent with a bare semver `version` label rather than `vmagent-*`.
      patch = ''
        def patch(data, map_strings):
            return map_strings(
                data,
                lambda s: s.replace('version=~"^vmagent.*"', 'job="vmagent"'),
            )
      '';
    })
    (fetchDashboard {
      name = "podman.json";
      id = 17639;
      revision = 1;
      hash = "sha256-6GMhl5OJ4EqR4Jmdq1SdD2Srsdzz6Jclo8YIQjZU90g=";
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
      # Targets carry `instance` rather than a custom `host` label.
      patch = ''
        def patch(data, map_strings):
            return map_strings(
                data,
                lambda s: (
                    s.replace('host=~"$host"', 'instance=~"$host"')
                    .replace("pdns_auth_cache_latency,host)", "pdns_auth_cache_latency,instance)")
                ),
            )
      '';
    })
    (fetchDashboard {
      name = "powerdns-recursor.json";
      id = 12404;
      revision = 3;
      hash = "sha256-Q2CLcKkHD5A0jpoBNm+S6S0bhcukZ1Ffy3jxSDaD1uk=";
      # Match our `pdns-recursor` job name and bare box-name `instance` label (no `:port`).
      patch = ''
        def patch(data, map_strings):
            data = map_strings(
                data,
                lambda s: (
                    s.replace('job="pdns-rec"', 'job="pdns-recursor"')
                    .replace('instance=~"($recursor).+"', 'instance=~"$recursor"')
                ),
            )
            for var in data.get("templating", {}).get("list", []):
                if var.get("name") == "recursor":
                    var["query"] = "label_values(pdns_recursor_uptime, instance)"
                    var["definition"] = var["query"]
                    var["regex"] = ""
            return data
      '';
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
{
  standard = pkgs.linkFarm "heimdall-grafana-dashboards" upstreamDashboards;
  custom = import ./custom-dashboards { inherit pkgs; };
}
