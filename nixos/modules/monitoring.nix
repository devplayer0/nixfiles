{ lib, pkgs, config, systems, assignments, allAssignments, ... }:
let
  inherit (builtins) attrValues any head filter length;
  inherit (lib)
    mkIf mkMerge mkOption optional optionalAttrs filterAttrs mapAttrsToList
    flatten unique groupBy concatMapStringsSep;
  inherit (lib.my) mkOpt' mkBoolOpt';
  inherit (lib.my.nft) matchSaddr;

  cfg = config.my.monitoring;

  hasDomain = d: a: any (x: x.domain == d) (attrValues a);

  inferSite = a:
    if hasDomain lib.my.c.colony.domain a then "colony"
    else if hasDomain lib.my.c.home.domain a then "home"
    else "remote";

  pickAddress = a:
    let
      candidates = [ "ctrs" "base" "vms" "routing" "hi" "untrusted" "internal" ];
      present = filter (k: (a ? ${k}) && (a.${k}.ipv4.address or null) != null) candidates;
    in
    if present != [ ] then a.${head present}.ipv4.address else "127.0.0.1";

  scraperAssignmentForSite = site:
    if site == "colony" then allAssignments.heimdall.internal
    else if site == "home" then allAssignments.sfh.hi
    else null;

  exporterListenAddr = if cfg.scraper.enable then "127.0.0.1" else "0.0.0.0";

  targetOpts = with lib.types; {
    options = {
      job = mkOpt' str null "Prometheus scrape job name.";
      port = mkOpt' port null "TCP port to scrape.";
      path = mkOpt' str "/metrics" "HTTP path for metrics.";
      scheme = mkOpt' (enum [ "http" "https" ]) "http" "HTTP scheme for scraping.";
      address = mkOpt' (nullOr str) null "Override target host/IP (defaults to the box's `scrapeAddress`).";
      openFirewall = mkBoolOpt' true "Whether to allow the site scraper through the firewall to `port`.";
      labels = mkOpt' (attrsOf str) { } "Extra Prometheus labels for this target.";
    };
  };

  mkTarget = { job, port, path ? "/metrics", scheme ? "http", address ? null, openFirewall ? true, labels ? { } }: {
    inherit job port path scheme address openFirewall labels;
  };

  builtinTargets =
    optional cfg.exporters.node.enable (mkTarget {
      job = "node";
      port = config.services.prometheus.exporters.node.port;
    })
    ++ optional cfg.exporters.postgres.enable (mkTarget {
      job = "postgres";
      port = config.services.prometheus.exporters.postgres.port;
    })
    ++ optional cfg.exporters.podman.enable (mkTarget {
      job = "podman";
      port = config.services.prometheus.exporters.podman.port;
    })
    ++ optional cfg.exporters.nginxVts.enable (mkTarget {
      job = "nginx";
      port = cfg.exporters.nginxVts.port;
    });

  allTargets = builtinTargets ++ cfg.extraTargets;
  exposedPorts = unique (map (t: t.port) (filter (t: t.openFirewall && t.address != "127.0.0.1") allTargets));
  scraperAssignment = scraperAssignmentForSite cfg.site;

  # Scrape targets for a site scraper (`heimdall` for colony, `sfh` for home) or a
  # standalone remote box (`britway`, `britnet`). Pre-filtering by `assignments` domain
  # keeps single-box evaluation fast and avoids cross-site recursion.
  siteDomain =
    if cfg.site == "colony" then lib.my.c.colony.domain
    else if cfg.site == "home" then lib.my.c.home.domain
    else null;

  peerSystems =
    if cfg.site == "remote" || siteDomain == null then { }
    else
      filterAttrs
        (name: sys:
          name != config.system.name
          && hasDomain siteDomain sys.assignments
          && sys.configuration.config.my.monitoring.enable
          && sys.configuration.config.my.monitoring.site == cfg.site)
        systems;

  renderTarget = instance: site: boxLabels: defaultAddr: t: {
    inherit (t) job path scheme;
    address = if t.address != null then t.address else defaultAddr;
    inherit (t) port;
    labels = {
      inherit instance site;
    } // boxLabels // t.labels;
  };

  selfTargets =
    map (renderTarget config.system.name cfg.site cfg.labels "127.0.0.1") allTargets
    ++ [
      {
        job = "vmagent";
        path = "/metrics";
        scheme = "http";
        address = "127.0.0.1";
        port = 8429;
        labels = {
          instance = config.system.name;
          inherit (cfg) site;
        } // cfg.labels;
      }
    ];

  peerTargets = flatten (
    mapAttrsToList
      (name: sys:
        let m = sys.configuration.config.my.monitoring; in
        map (renderTarget name m.site m.labels m.scrapeAddress) m.targets)
      peerSystems
  );

  allScrapedTargets = selfTargets ++ peerTargets;
  groupedTargets = groupBy (t: t.job) allScrapedTargets;

  scrapeConfigs = mapAttrsToList
    (job: targets:
      let first = head targets; in
      {
        job_name = job;
        metrics_path = first.path;
        static_configs = map (t: {
          targets = [ "${t.address}:${toString t.port}" ];
          inherit (t) labels;
        }) targets;
      } // optionalAttrs (first.scheme != "http") {
        inherit (first) scheme;
      })
    groupedTargets;

  defaultRemoteWriteUrl =
    if config.system.name == "heimdall" then
      "http://127.0.0.1:8428/api/v1/write"
    else if cfg.site == "home" || (assignments ? as211024) then
      "http://${allAssignments.heimdall.internal.ipv4.address}:8428/api/v1/write"
    else
      "https://graphs.${lib.my.c.pubDomain}/vm/api/v1/write";
in
{
  options.my.monitoring = with lib.types; {
    enable = mkOpt' bool (config.my.server.enable && !config.my.build.isDevVM)
      "Whether to export Prometheus metrics from this box.";

    site = mkOpt' (enum [ "colony" "home" "remote" ]) (inferSite assignments)
      "Site this box belongs to; determines which `vmagent` scrapes it.";

    scrapeAddress = mkOpt' str (if cfg.site == "remote" then "127.0.0.1" else pickAddress assignments)
      "Address the site's `vmagent` uses to scrape this box.";

    labels = mkOpt' (attrsOf str) { }
      "Extra Prometheus labels attached to every target scraped from this box.";

    exporters = {
      node = {
        enable = mkBoolOpt' true "Whether to run `prometheus-node-exporter`.";
        enabledCollectors = mkOpt' (listOf str) [ "systemd" "processes" "tcpstat" "ethtool" ]
          "Extra `node_exporter` collectors to enable.";
      };

      postgres = {
        enable = mkOpt' bool config.services.postgresql.enable
          "Whether to run `prometheus-postgres-exporter`.";
      };

      podman = {
        enable = mkOpt' bool config.virtualisation.podman.enable
          "Whether to run `prometheus-podman-exporter`.";
      };

      nginxVts = {
        enable = mkOpt' bool config.services.nginx.enable
          "Whether to expose nginx VTS Prometheus metrics on a dedicated internal listener.";
        port = mkOpt' port 9913
          "TCP port for the internal nginx VTS metrics listener.";
      };
    };

    extraTargets = mkOpt' (listOf (submodule targetOpts)) [ ]
      "Additional Prometheus targets exposed by this box.";

    targets = mkOption {
      type = listOf (submodule targetOpts);
      readOnly = true;
      default = allTargets;
      description = "Resolved list of Prometheus targets exposed by this box.";
    };

    scraper = {
      enable = mkOpt' bool (cfg.enable && cfg.site == "remote")
        "Whether this box runs `vmagent` to scrape its site (or itself on remote boxes) and remote-write to VictoriaMetrics.";

      scrapeInterval = mkOpt' str "15s" "Default `vmagent` scrape interval.";

      remoteWriteUrl = mkOpt' str defaultRemoteWriteUrl
        "VictoriaMetrics remote-write endpoint URL.";

      maxDiskUsage = mkOpt' str "512MB"
        "Maximum on-disk buffer size for `vmagent` when the remote-write target is unreachable.";

      extraScrapeConfigs = mkOpt' (listOf attrs) [ ]
        "Additional raw Prometheus `scrape_configs` entries merged into `vmagent`.";

      credentials = mkOpt' (attrsOf path) { }
        "Credential files loaded into `vmagent` via systemd `LoadCredential` (available under `/run/credentials/vmagent.service/<name>`).";
    };
  };

  config = mkMerge [
    (mkIf cfg.enable {
      services.prometheus.exporters = {
        node = mkIf cfg.exporters.node.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          inherit (cfg.exporters.node) enabledCollectors;
          extraFlags = [
            "--collector.textfile.directory=/run/prometheus-node-exporter/textfile"
          ];
        };

        postgres = mkIf cfg.exporters.postgres.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          runAsLocalSuperUser = true;
        };

        podman = mkIf cfg.exporters.podman.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          collector.enhanceMetrics = true;
        };
      };

      services.nginx = mkIf cfg.exporters.nginxVts.enable {
        additionalModules = [ pkgs.nginxModules.vts ];
        appendHttpConfig = ''
          vhost_traffic_status_zone;
        '';
        virtualHosts."_monitoring_vts" = {
          listen =
            if cfg.scraper.enable then
              [ { addr = "127.0.0.1"; port = cfg.exporters.nginxVts.port; } ]
            else [
              { addr = "0.0.0.0"; port = cfg.exporters.nginxVts.port; }
              { addr = "[::]"; port = cfg.exporters.nginxVts.port; }
            ];
          locations."= /metrics".extraConfig = ''
            access_log off;
            vhost_traffic_status_display;
            vhost_traffic_status_display_format prometheus;
          '';
        };
      };

      systemd.tmpfiles.rules = mkIf cfg.exporters.node.enable [
        "d /run/prometheus-node-exporter/textfile 0755 root root -"
      ];

      # Only the site's scraper may reach exporter ports; remote boxes bind to loopback.
      my.firewall.extraRules = mkIf (scraperAssignment != null && !cfg.scraper.enable && exposedPorts != [ ]) ''
        table inet filter {
          chain input {
            ${matchSaddr scraperAssignment "tcp dport { ${concatMapStringsSep ", " toString exposedPorts} } accept"}
          }
        }
      '';
    })

    (mkIf cfg.scraper.enable {
      assertions = mapAttrsToList
        (job: targets: {
          assertion = length (unique (map (t: "${t.scheme}:${t.path}") targets)) == 1;
          message = "my.monitoring scrape job `${job}` has targets with mismatched `scheme` or `path`";
        })
        groupedTargets;

      my.secrets.files."heimdall/ingest-password.txt" = { };

      systemd.services.vmagent.serviceConfig.LoadCredential = mkIf (cfg.scraper.credentials != { }) (
        mapAttrsToList (name: path: "${name}:${path}") cfg.scraper.credentials
      );

      services.vmagent = {
        enable = true;
        # `checkConfig` runs `-dryRun` in the sandbox without systemd `LoadCredential` files.
        checkConfig = false;

        remoteWrite = {
          url = cfg.scraper.remoteWriteUrl;
          basicAuthUsername = "metrics";
          basicAuthPasswordFile = config.age.secrets."heimdall/ingest-password.txt".path;
        };

        extraArgs = [
          "-httpListenAddr=127.0.0.1:8429"
          "-remoteWrite.maxDiskUsagePerURL=${cfg.scraper.maxDiskUsage}"
        ];

        prometheusConfig = {
          global = {
            scrape_interval = cfg.scraper.scrapeInterval;
          };
          scrape_configs = scrapeConfigs ++ cfg.scraper.extraScrapeConfigs;
        };
      };
    })
  ];
}
