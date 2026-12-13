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

    assignments = {
      hi = {
        name = "huginn-ctr";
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
      };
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

    configuration = { lib, config, assignments, allAssignments, ... }:
    let
      inherit (lib) mkMerge;
      inherit (lib.my) networkdAssignment;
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
            ];
          };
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
