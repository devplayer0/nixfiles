{ lib, pkgs, config, systems, assignments, allAssignments, ... }:
let
  inherit (builtins) attrNames attrValues any head filter isString length;
  inherit (lib)
    mkIf mkMerge mkForce mkDefault mkOption optional optionalAttrs filterAttrs mapAttrs' mapAttrsToList
    nameValuePair flatten unique groupBy concatMapStringsSep findFirst splitString;
  inherit (lib.my) mkOpt' mkBoolOpt';
  inherit (lib.my.nft) matchSaddr;

  cfg = config.my.monitoring;
  monCfg = lib.my.c.monitoring;
  siteNames = attrNames monCfg.sites;

  hasDomain = d: a: any (x: x.domain == d) (attrValues a);

  inferSite = a:
    findFirst (s: hasDomain monCfg.sites.${s}.domain a) "remote" siteNames;

  siteDef = monCfg.sites.${cfg.site} or null;

  pickAddress = a:
    let
      candidates = if siteDef != null then siteDef.scrapeAssignments else [ "internal" ];
      present = filter (k: (a ? ${k}) && (a.${k}.ipv4.address or null) != null) candidates;
    in
    if present != [ ] then a.${head present}.ipv4.address else "127.0.0.1";

  scraperAssignment =
    if siteDef != null then siteDef.scraper allAssignments else null;

  exporterListenAddr = if cfg.scraper.enable then "127.0.0.1" else "0.0.0.0";

  hasWireguard = any (nd: (nd.netdevConfig.Kind or null) == "wireguard")
    (attrValues config.systemd.network.netdevs);

  anubisUnixInstances = filterAttrs
    (_: i: (i.enable or false) && (i.settings.METRICS_BIND_NETWORK or null) == "unix" && (i.settings.METRICS_BIND or null) != null)
    (config.services.anubis.instances or { });

  # PowerDNS binds dual-stack `::`; include IPv4-mapped forms so `allow-from` accepts IPv4 scrapes.
  scraperAllowFrom =
    if scraperAssignment == null then [ ]
    else
      optional (scraperAssignment.ipv4.address != null) scraperAssignment.ipv4.address
      ++ optional (scraperAssignment.ipv4.address != null) "::ffff:${scraperAssignment.ipv4.address}"
      ++ optional (scraperAssignment.ipv6.address != null) scraperAssignment.ipv6.address;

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

  blackboxTargetOpts = with lib.types; {
    options = {
      target = mkOpt' str null "Target address or URL to probe.";
      labels = mkOpt' (attrsOf str) { } "Extra Prometheus labels attached to this probe target.";
    };
  };

  blackboxProbeOpts = with lib.types; {
    options = {
      module = mkOpt' str null "Blackbox exporter module name for this probe job.";
      targets = mkOpt' (listOf (either str (submodule blackboxTargetOpts))) [ ]
        "Targets to probe with this module (strings or `{ target; labels; }` entries).";
      scrapeInterval = mkOpt' (nullOr str) null "Optional scrape interval override for this probe job.";
    };
  };

  defaultBlackboxModules = {
    http_2xx = {
      prober = "http";
      timeout = "10s";
      http = {
        follow_redirects = true;
        preferred_ip_protocol = "ip4";
      };
    };
    tcp_connect = {
      prober = "tcp";
      timeout = "5s";
    };
    tcp_tls = {
      prober = "tcp";
      timeout = "5s";
      tcp.tls = true;
    };
    smtp_starttls = {
      prober = "tcp";
      timeout = "5s";
      tcp.query_response = [
        { expect = "^220 "; }
        { send = "EHLO ${monCfg.probeEhloHost}"; }
        { expect = "^250[- ]STARTTLS"; }
        { send = "STARTTLS"; }
        { expect = "^220 "; }
        { starttls = true; }
        { send = "EHLO ${monCfg.probeEhloHost}"; }
        { expect = "^250 "; }
        { send = "QUIT"; }
      ];
    };
    icmp = {
      prober = "icmp";
      timeout = "5s";
    };
  };

  mkTarget = { job, port, path ? "/metrics", scheme ? "http", address ? null, openFirewall ? true, labels ? { } }: {
    inherit job port path scheme address openFirewall labels;
  };

  lvmMetricsCollector = pkgs.writers.writePython3 "lvm-metrics" { }
    (builtins.readFile ./lvm-metrics.py);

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
    })
    ++ optional cfg.exporters.bird.enable (mkTarget {
      job = "bird";
      port = config.services.prometheus.exporters.bird.port;
    })
    ++ optional cfg.exporters.wireguard.enable (mkTarget {
      job = "wireguard";
      port = config.services.prometheus.exporters.wireguard.port;
    })
    ++ optional cfg.exporters.kea.enable (mkTarget {
      job = "kea";
      port = config.services.prometheus.exporters.kea.port;
    })
    ++ optional cfg.exporters.pdnsAuth.enable (mkTarget {
      job = "pdns-auth";
      port = cfg.exporters.pdnsAuth.port;
    })
    ++ optional cfg.exporters.pdnsRecursor.enable (mkTarget {
      job = "pdns-recursor";
      port = cfg.exporters.pdnsRecursor.port;
    })
    ++ optional cfg.exporters.smartctl.enable (mkTarget {
      job = "smartctl";
      port = config.services.prometheus.exporters.smartctl.port;
    })
    ++ optional cfg.exporters.ipmi.enable (mkTarget {
      job = "ipmi";
      port = config.services.prometheus.exporters.ipmi.port;
    })
    ++ (if cfg.exporters.anubis.enable && cfg.exporters.nginxVts.enable then
      mapAttrsToList
        (name: _: mkTarget {
          job = "anubis";
          port = cfg.exporters.nginxVts.port;
          path = "/anubis/${name}";
          openFirewall = false;
          labels.anubis_instance = name;
        })
        anubisUnixInstances
    else [ ]);

  allTargets = builtinTargets ++ cfg.extraTargets;
  exposedPorts = unique (map (t: t.port) (filter (t: t.openFirewall && t.address != "127.0.0.1") allTargets));

  # Scrape targets for a site scraper or a standalone remote box. Pre-filtering by
  # `assignments` domain keeps single-box evaluation fast and avoids cross-site recursion.
  siteDomain = if siteDef != null then siteDef.domain else null;

  peerSystems =
    if cfg.site == "remote" || siteDomain == null then { }
    else
      filterAttrs
        (name: sys:
          name != config.system.name
          && hasDomain siteDomain sys.assignments
          && sys.rendered.config.my.monitoring.enable
          && sys.rendered.config.my.monitoring.site == cfg.site)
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
        let m = sys.rendered.config.my.monitoring; in
        map (renderTarget name m.site m.labels m.scrapeAddress) m.targets)
      peerSystems
  );

  allScrapedTargets = selfTargets ++ peerTargets;
  groupedTargets = groupBy (t: t.job) allScrapedTargets;

  scrapeConfigs = mapAttrsToList
    (job: targets:
      let
        first = head targets;
        uniformPath = length (unique (map (t: t.path) targets)) == 1;
      in
      {
        job_name = job;
        static_configs = map (t: {
          targets = [ "${t.address}:${toString t.port}" ];
          labels = t.labels // optionalAttrs (!uniformPath) {
            __metrics_path__ = t.path;
          };
        }) targets;
      } // optionalAttrs uniformPath {
        metrics_path = first.path;
      } // optionalAttrs (first.scheme != "http") {
        inherit (first) scheme;
      })
    groupedTargets;

  sourceSite =
    let
      domainAssigned = filter (a: (a.domain or "") != "") (attrValues assignments);
    in
    if (siteDef.siteCode or null) != null then siteDef.siteCode
    else if (assignments.mesh.domain or "") != "" then head (splitString "." assignments.mesh.domain)
    else if domainAssigned != [ ] then head (splitString "." (head domainAssigned).domain)
    else cfg.site;

  blackboxPort = config.services.prometheus.exporters.blackbox.port;
  blackboxScrapeConfigs =
    if !cfg.scraper.blackbox.enable then [ ]
    else
      mapAttrsToList
        (name: probe:
          let
            baseLabels = {
              probe_module = probe.module;
              source = config.system.name;
              source_site = sourceSite;
              inherit (cfg) site;
            };
            plainTargets = filter isString probe.targets;
            labeledTargets = filter (t: !isString t) probe.targets;
            staticConfigs =
              optional (plainTargets != [ ]) {
                targets = plainTargets;
                labels = baseLabels;
              }
              ++ map
                (t: {
                  targets = [ t.target ];
                  labels = baseLabels // t.labels;
                })
                labeledTargets;
          in
          {
            job_name = "blackbox-${name}";
            metrics_path = "/probe";
            params.module = [ probe.module ];
            static_configs = staticConfigs;
            relabel_configs = [
              {
                source_labels = [ "__address__" ];
                target_label = "__param_target";
              }
              {
                source_labels = [ "__param_target" ];
                target_label = "instance";
              }
              {
                target_label = "__address__";
                replacement = "127.0.0.1:${toString blackboxPort}";
              }
            ];
          } // optionalAttrs (probe.scrapeInterval != null) {
            scrape_interval = probe.scrapeInterval;
          })
        cfg.scraper.blackbox.probes;

  defaultRemoteWriteUrl =
    if config.system.name == monCfg.ingestHost then
      "http://127.0.0.1:8428/api/v1/write"
    else if (siteDef.directRemoteWrite or false)
      || any (k: assignments ? ${k}) monCfg.directRemoteWriteAssignments then
      monCfg.directRemoteWriteUrl allAssignments
    else
      monCfg.publicRemoteWriteUrl;
in
{
  options.my.monitoring = with lib.types; {
    enable = mkOpt' bool (config.my.server.enable && !config.my.build.isDevVM)
      "Whether to export Prometheus metrics from this box.";

    site = mkOpt' (enum (siteNames ++ [ "remote" ])) (inferSite assignments)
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

      bird = {
        enable = mkOpt' bool config.my.bgp.enable
          "Whether to run `prometheus-bird-exporter`.";
      };

      wireguard = {
        enable = mkOpt' bool hasWireguard
          "Whether to run `prometheus-wireguard-exporter`.";
      };

      kea = {
        enable = mkOpt' bool config.services.kea.dhcp4.enable
          "Whether to run `prometheus-kea-exporter` against Kea DHCP4's control socket.";
        socketPath = mkOpt' str "/run/kea/kea-dhcp4.socket"
          "Unix control socket path shared between Kea DHCP4 and `kea-exporter`.";
      };

      pdnsAuth = {
        enable = mkOpt' bool config.my.pdns.auth.enable
          "Whether to expose PowerDNS Authoritative `/metrics` to the site scraper.";
        port = mkOpt' port 8081
          "PowerDNS Authoritative webserver TCP port.";
      };

      pdnsRecursor = {
        enable = mkOpt' bool config.my.pdns.recursor.enable
          "Whether to expose PowerDNS Recursor `/metrics` to the site scraper.";
        port = mkOpt' port 8082
          "PowerDNS Recursor webserver TCP port.";
      };

      smartctl = {
        enable = mkOpt' bool config.services.smartd.enable
          "Whether to run `prometheus-smartctl-exporter`.";
        devices = mkOpt' (listOf str) [ ]
          "Explicit list of disk device paths to monitor (autodiscovered when empty).";
      };

      ipmi = {
        enable = mkBoolOpt' false
          "Whether to run `prometheus-ipmi-exporter` against local `/dev/ipmi0`.";
        excludeSensorIds = mkOpt' (listOf ints.unsigned) [ ]
          "Numeric FreeIPMI sensor IDs to exclude from collection.";
      };

      anubis = {
        enable = mkOpt' bool (anubisUnixInstances != { })
          "Whether to proxy enabled Anubis Unix metrics sockets through `_monitoring_vts` for scraping.";
      };

      lvm = {
        enable = mkOpt' bool (config.services.lvm.boot.thin.enable || config.services.lvm.dmeventd.enable)
          "Whether to run the LVM thin-pool and RAID textfile collector for `node_exporter`.";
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

      blackbox = {
        enable = mkBoolOpt' false
          "Whether to run `prometheus-blackbox-exporter` locally on this scraper.";
        modules = mkOpt' (attrsOf attrs) { }
          "Additional or overridden blackbox exporter probe modules merged with the built-in defaults.";
        probes = mkOpt' (attrsOf (submodule blackboxProbeOpts)) { }
          "Probe jobs scraped through local `blackbox_exporter`.";
      };
    };
  };

  config = mkMerge [
    (mkIf (cfg.enable && config.boot.isContainer) {
      my.monitoring.labels.container = mkDefault "true";
    })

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

        bird = mkIf cfg.exporters.bird.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          birdVersion = 2;
          birdSocket = "/run/bird/bird.ctl";
          newMetricFormat = true;
        };

        wireguard = mkIf cfg.exporters.wireguard.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          latestHandshakeDelay = true;
          withRemoteIp = true;
        };

        kea = mkIf cfg.exporters.kea.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          user = "kea";
          group = "kea";
          targets = [ cfg.exporters.kea.socketPath ];
        };

        smartctl = mkIf cfg.exporters.smartctl.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          inherit (cfg.exporters.smartctl) devices;
        };

        ipmi = mkIf cfg.exporters.ipmi.enable {
          enable = true;
          listenAddress = exporterListenAddr;
          configFile = (pkgs.formats.yaml { }).generate "ipmi-exporter.yml" {
            modules.default = {
              collectors = [ "bmc" "ipmi" "chassis" "dcmi" "sel" ];
            } // optionalAttrs (cfg.exporters.ipmi.excludeSensorIds != [ ]) {
              exclude_sensor_ids = cfg.exporters.ipmi.excludeSensorIds;
            };
          };
        };
      };

      boot.kernelModules = mkIf cfg.exporters.ipmi.enable [ "ipmi_devintf" "ipmi_si" ];

      systemd.services.prometheus-ipmi-exporter = mkIf cfg.exporters.ipmi.enable {
        serviceConfig = {
          DynamicUser = mkForce false;
          User = mkForce "root";
          Group = mkForce "root";
          PrivateDevices = mkForce false;
          DeviceAllow = mkForce [ "/dev/ipmi0 rw" ];
          CapabilityBoundingSet = mkForce [ "CAP_SYS_RAWIO" ];
        };
      };

      systemd.services.prometheus-lvm-metrics = mkIf (cfg.exporters.node.enable && cfg.exporters.lvm.enable) {
        description = "Export LVM thin-pool and RAID metrics for node_exporter";
        path = [ pkgs.lvm2.bin ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = "${lvmMetricsCollector} /run/prometheus-node-exporter/textfile/lvm.prom";
        };
      };

      systemd.timers.prometheus-lvm-metrics = mkIf (cfg.exporters.node.enable && cfg.exporters.lvm.enable) {
        description = "Periodically export LVM thin-pool and RAID metrics";
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnBootSec = "30s";
          OnUnitActiveSec = "60s";
        };
      };

      services.kea.dhcp4.settings = mkIf cfg.exporters.kea.enable {
        control-socket = {
          socket-type = "unix";
          socket-name = cfg.exporters.kea.socketPath;
        };
      };

      # Match `kea-dhcp4-server`'s static `kea` user and `0750` runtime directory mode (Kea 3
      # rejects control-socket directories looser than 0750; upstream defaults to 0755).
      systemd.services.prometheus-kea-exporter = mkIf cfg.exporters.kea.enable {
        serviceConfig = {
          DynamicUser = mkForce false;
          RuntimeDirectoryMode = "0750";
          RestartSec = 5;
        };
      };

      # Upstream's smartctl udev rule only runs on `ACTION=="add"`, so grant the ACL on
      # existing `/dev/nvme*` character devices before starting the exporter on live switches.
      systemd.services.prometheus-smartctl-exporter = mkIf cfg.exporters.smartctl.enable {
        serviceConfig.ExecStartPre = [
          "+${pkgs.writeShellScript "smartctl-nvme-acl" ''
            for dev in /dev/nvme[0-9]*; do
              if [ -c "$dev" ]; then
                ${pkgs.acl}/bin/setfacl -m g:smartctl-exporter-access:rw "$dev"
              fi
            done
          ''}"
        ];
      };

      my.pdns.auth.settings = mkIf (cfg.exporters.pdnsAuth.enable && scraperAllowFrom != [ ]) {
        webserver-allow-from = scraperAllowFrom;
      };

      services.pdns-recursor.settings.webservice = mkIf cfg.exporters.pdnsRecursor.enable {
        allow_from = [ "::ffff:127.0.0.1" ] ++ scraperAllowFrom;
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
          locations = mkMerge [
            {
              "= /metrics".extraConfig = ''
                access_log off;
                vhost_traffic_status_display;
                vhost_traffic_status_display_format prometheus;
              '';
            }
            (mkIf cfg.exporters.anubis.enable (mapAttrs'
              (name: inst: nameValuePair "= /anubis/${name}" {
                extraConfig = ''
                  access_log off;
                  proxy_pass http://unix:${inst.settings.METRICS_BIND}:/metrics;
                '';
              })
              anubisUnixInstances))
          ];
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
          assertion = length (unique (map (t: t.scheme) targets)) == 1;
          message = "my.monitoring scrape job `${job}` has targets with mismatched `scheme`";
        })
        groupedTargets;

      my.secrets.files.${monCfg.ingestPasswordSecret} = { };

      services.prometheus.exporters.blackbox = mkIf cfg.scraper.blackbox.enable {
        enable = true;
        listenAddress = "127.0.0.1";
        configFile = (pkgs.formats.yaml { }).generate "blackbox.yml" {
          modules = defaultBlackboxModules // cfg.scraper.blackbox.modules;
        };
      };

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
          basicAuthPasswordFile = config.age.secrets.${monCfg.ingestPasswordSecret}.path;
        };

        extraArgs = [
          "-httpListenAddr=127.0.0.1:8429"
          "-remoteWrite.maxDiskUsagePerURL=${cfg.scraper.maxDiskUsage}"
        ];

        prometheusConfig = {
          global = {
            scrape_interval = cfg.scraper.scrapeInterval;
          };
          scrape_configs = scrapeConfigs ++ blackboxScrapeConfigs ++ cfg.scraper.extraScrapeConfigs;
        };
      };
    })
  ];
}
