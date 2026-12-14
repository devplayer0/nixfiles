{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c.home) domain prefixes vips vlanDns hiMTU;
in
{
  nixos.systems.huginn = { config, ... }: {
    system = "x86_64-linux";
    nixpkgs = "mine";
    rendered = config.configuration.config.my.asContainer;

    assignments = lib.my.withPub { name = "huginn-ctr"; index = 6; block = lib.my.c.as211024.blocks.v4.home; } {
      inherit domain;
      mtu = hiMTU;
      ipv4 = {
        address = net.cidr.host 104 prefixes.hi.v4;
        mask = 22;
        gateway = vips.hi.v4;
      };
      ipv6 = {
        iid = "::5:4";
        address = net.cidr.host (65536*5+4) prefixes.hi.v6;
      };
    } // {
      core = {
        inherit domain;
        name = "huginn-ctr-core";
        mtu = 1500;
        ipv4 = {
          address = net.cidr.host 22 prefixes.core.v4;
          gateway = null;
        };
      };
    };

    configuration = { lib, pkgs, config, assignments, allAssignments, ... }:
    let
      inherit (lib) mkMerge;
      inherit (lib.my) networkdAssignment;

      snmpPort = config.services.prometheus.exporters.snmp.port;
      # Narrow `mikrotik` from the whole `1.3.6.1.4.1.14988` tree to health (`.1.1.3`),
      # optics (`.1.1.19`), and RouterOS 7 wifi (`.1.1.21`): walking the 69-column
      # `mtxrInterfaceStats` table times out on `dave`'s 650 MHz MIPS CPU, and `if_mib`
      # already provides 64-bit interface counters and error/discard rates.
      snmpModulesConfig = pkgs.runCommand "snmp-modules.yml" { } ''
        ${pkgs.gnused}/bin/sed 's/^    - 1\.3\.6\.1\.4\.1\.14988$/    - 1.3.6.1.4.1.14988.1.1.3\n    - 1.3.6.1.4.1.14988.1.1.19\n    - 1.3.6.1.4.1.14988.1.1.21/' \
          ${pkgs.prometheus-snmp-exporter.src}/snmp.yml > $out
      '';
      snmpAuthConfig = (pkgs.formats.yaml { }).generate "snmp-auth.yml" {
        auths.huginn_v3 = {
          version = 3;
          security_level = "authPriv";
          username = "huginn";
          auth_protocol = "SHA";
          password = "$SNMP_AUTH_PASSWORD";
          priv_protocol = "AES";
          priv_password = "$SNMP_PRIV_PASSWORD";
        };
      };

      mkSnmpJob = { name, modules, targets, auth ? "huginn_v3", interval ? "30s", timeout ? "20s" }: {
        job_name = name;
        metrics_path = "/snmp";
        scrape_interval = interval;
        scrape_timeout = timeout;
        params = {
          module = modules;
          auth = [ auth ];
        };
        static_configs = map
          (t: {
            targets = [ t.target ];
            labels = {
              instance = t.name;
              site = "home";
            } // (t.labels or { });
          })
          targets;
        relabel_configs = [
          {
            source_labels = [ "__address__" ];
            target_label = "__param_target";
          }
          {
            target_label = "__address__";
            replacement = "127.0.0.1:${toString snmpPort}";
          }
        ];
      };
    in
    {
      config = {
        my = {
          deploy.enable = false;
          server.enable = true;

          secrets = {
            key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA3ZjHTR4ack1Nz4hTe/D+zyUxIyeVj3HwvXl1sl2Zm9";
            files = {
              # Shared with `hass` so `vmagent` can authenticate to `/api/prometheus`
              "hass/cli-token.txt" = { };
              "huginn/snmp.env" = { };
            };
          };

          monitoring.scraper = {
            enable = true;
            credentials."hass-token" = config.age.secrets."hass/cli-token.txt".path;
            blackbox = {
              enable = true;
              modules = {
                dns_recursive = {
                  prober = "dns";
                  timeout = "5s";
                  dns = {
                    transport_protocol = "udp";
                    query_name = lib.my.c.pubDomain;
                    query_type = "A";
                    valid_rcodes = [ "NOERROR" ];
                  };
                };
                dns_auth_home = {
                  prober = "dns";
                  timeout = "5s";
                  dns = {
                    transport_protocol = "udp";
                    query_name = domain;
                    query_type = "SOA";
                    valid_rcodes = [ "NOERROR" ];
                  };
                };
              };
              probes = {
                dns-recursive = {
                  module = "dns_recursive";
                  scrapeInterval = "30s";
                  targets = [
                    "${vips.hi.v4}:53"
                    "${vips.lo.v4}:53"
                    "${allAssignments.river.hi.ipv4.address}:53"
                    "${allAssignments.stream.hi.ipv4.address}:53"
                  ];
                };
                dns-auth = {
                  module = "dns_auth_home";
                  scrapeInterval = "30s";
                  targets = [
                    "${allAssignments.river.hi.ipv4.address}:5353"
                    "${allAssignments.stream.hi.ipv4.address}:5353"
                  ];
                };
                icmp = {
                  module = "icmp";
                  scrapeInterval = "30s";
                  targets = [
                    { target = "jim.${domain}"; labels.target_name = "jim"; }
                    { target = "dave.${domain}"; labels.target_name = "dave"; }
                    { target = "brian.${domain}"; labels.target_name = "brian"; }
                    { target = "shytzel.${domain}"; labels.target_name = "shytzel"; }
                    { target = net.cidr.host 30 prefixes.core.v4; labels.target_name = "fergal"; }
                    { target = "vibe.${domain}"; labels.target_name = "vibe"; }
                    { target = "wave.${domain}"; labels.target_name = "wave"; }
                    { target = "ups.${domain}"; labels.target_name = "ups"; }
                    { target = "palace-kvm.${domain}"; labels.target_name = "palace-kvm"; }
                  ];
                };
                icmp-mesh = {
                  module = "icmp";
                  scrapeInterval = "30s";
                  targets = lib.my.c.monitoring.interSiteProbeTargets allAssignments;
                };
                icmp-internet = {
                  module = "icmp";
                  scrapeInterval = "30s";
                  targets = lib.my.c.monitoring.internetProbeTargets;
                };
              };
            };
            extraScrapeConfigs = [
              {
                job_name = "home-assistant";
                metrics_path = "/api/prometheus";
                bearer_token_file = "/run/credentials/vmagent.service/hass-token";
                static_configs = [
                  {
                    targets = [ "${allAssignments.hass.hi.ipv4.address}:8123" ];
                    labels = {
                      instance = "hass";
                      site = "home";
                    };
                  }
                ];
              }
              (mkSnmpJob {
                name = "snmp-mikrotik";
                interval = "45s";
                timeout = "35s";
                modules = [ "mikrotik" "if_mib" "system" "hrSystem" "hrStorage" "hrDevice" ];
                targets = [
                  { name = "jim"; target = "jim.${domain}"; labels.role = "switch"; }
                  { name = "dave"; target = "dave.${domain}"; labels.role = "switch"; }
                  { name = "vibe"; target = "vibe.${domain}"; labels.role = "ap"; }
                ];
              })
              (mkSnmpJob {
                name = "snmp-ups";
                modules = [ "apcups" "system" ];
                targets = [
                  { name = "ups"; target = "ups.${domain}"; labels.role = "ups"; }
                ];
              })
              (mkSnmpJob {
                name = "snmp-switch";
                modules = [ "if_mib" "system" ];
                targets = [
                  { name = "shytzel"; target = "shytzel.${domain}"; labels.role = "switch"; }
                ];
              })
              {
                job_name = "openwrt";
                scrape_interval = "30s";
                static_configs = [
                  {
                    targets = [ "wave.${domain}:9100" ];
                    labels = {
                      instance = "wave";
                      site = "home";
                      role = "ap";
                    };
                  }
                  {
                    targets = [ "${net.cidr.host 30 prefixes.core.v4}:9100" ];
                    labels = {
                      instance = "fergal";
                      site = "home";
                      role = "switch";
                    };
                  }
                ];
              }
            ];
          };
        };

        services.prometheus.exporters.snmp = {
          enable = true;
          listenAddress = "127.0.0.1";
          configurationPath = snmpModulesConfig;
          environmentFile = config.age.secrets."huginn/snmp.env".path;
          extraFlags = [ "--config.file=${snmpAuthConfig}" ];
        };

        systemd = {
          network.networks = {
            "80-container-host0" = mkMerge [
              (networkdAssignment "host0" assignments.hi)
              { networkConfig = vlanDns "hi"; }
            ];
            "80-lan-core" = networkdAssignment "lan-core" assignments.core;
          };
        };
      };
    };
  };
}
