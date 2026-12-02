{ lib, config, systems, assignments, allAssignments, ... }:
let
  inherit (builtins) attrValues any head filter;
  inherit (lib)
    mkIf mkMerge mkOption optional filterAttrs mapAttrsToList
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

  targetOpts = with lib.types; {
    options = {
      job = mkOpt' str null "Prometheus scrape job name.";
      port = mkOpt' port null "TCP port to scrape.";
      path = mkOpt' str "/metrics" "HTTP path for metrics.";
      address = mkOpt' (nullOr str) null "Override target host/IP (defaults to the box's `scrapeAddress`).";
      labels = mkOpt' (attrsOf str) { } "Extra Prometheus labels for this target.";
    };
  };

  nodeTarget = optional cfg.exporters.node.enable {
    job = "node";
    port = config.services.prometheus.exporters.node.port;
    path = "/metrics";
    address = null;
    labels = { };
  };

  allTargets = nodeTarget ++ cfg.extraTargets;
  exposedPorts = unique (map (t: t.port) allTargets);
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
    inherit (t) job path;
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

  scrapeConfigs = mapAttrsToList
    (job: targets: {
      job_name = job;
      metrics_path = (head targets).path;
      static_configs = map (t: {
        targets = [ "${t.address}:${toString t.port}" ];
        inherit (t) labels;
      }) targets;
    })
    (groupBy (t: t.job) allScrapedTargets);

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
    };
  };

  config = mkMerge [
    (mkIf cfg.enable {
      services.prometheus.exporters.node = mkIf cfg.exporters.node.enable {
        enable = true;
        listenAddress = if cfg.scraper.enable then "127.0.0.1" else "0.0.0.0";
        inherit (cfg.exporters.node) enabledCollectors;
        extraFlags = [
          "--collector.textfile.directory=/run/prometheus-node-exporter/textfile"
        ];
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
      my.secrets.files."heimdall/ingest-password.txt" = { };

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
          scrape_configs = scrapeConfigs;
        };
      };
    })
  ];
}
