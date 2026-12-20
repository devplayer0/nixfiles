{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.colony) domain prefixes;
in
{
  nixos.systems.heimdall = { config, ... }: {
    system = "x86_64-linux";
    nixpkgs = "mine";
    rendered = config.configuration.config.my.asContainer;

    assignments = {
      internal = {
        name = "heimdall-ctr";
        inherit domain;
        ipv4.address = net.cidr.host 12 prefixes.ctrs.v4;
        ipv6 = {
          iid = "::c";
          address = net.cidr.host 12 prefixes.ctrs.v6;
        };
      };
    };

    configuration = { lib, pkgs, config, assignments, allAssignments, ... }:
    let
      inherit (lib) mkMerge;
      inherit (lib.my) networkdAssignment;
      inherit (lib.my.nft) matchSaddr;

      dashboards = import ./dashboards.nix { inherit pkgs; };
      vmPort = 8428;
      grafanaPort = 3000;
    in
    {
      imports = [ ./treehouse.nix ];

      config = mkMerge [
        {
          my = {
            deploy.enable = false;
            server.enable = true;

            secrets = {
              key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIByxjNS0V9k+bqOMN1k5nPuCRd5jrVv0uJQII3WhgGyQ";
              files = {
                "heimdall/grafana-oidc-secret.txt" = {
                  owner = "grafana";
                  group = "grafana";
                };
                "heimdall/grafana-secret-key.txt" = {
                  owner = "grafana";
                  group = "grafana";
                };
                # Read by VictoriaMetrics and vmagent via systemd `LoadCredential` (as root)
                # and by Grafana via `$__file{...}`.
                "heimdall/ingest-password.txt" = {
                  owner = "grafana";
                  group = "grafana";
                };
              };
            };

            monitoring = {
              scraper = {
                enable = true;
                blackbox = {
                  enable = true;
                  modules = {
                    dns_recursive = {
                      prober = "dns";
                      timeout = "5s";
                      dns = {
                        transport_protocol = "udp";
                        query_name = pubDomain;
                        query_type = "A";
                        valid_rcodes = [ "NOERROR" ];
                      };
                    };
                    dns_auth_colony = {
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
                    http = {
                      module = "http_2xx";
                      scrapeInterval = "30s";
                      targets = [
                        "https://${pubDomain}"
                        "https://id.${pubDomain}"
                        "https://graphs.${pubDomain}"
                        "https://git.${pubDomain}/api/v1/version"
                        "https://hs.${pubDomain}"
                        "https://pass.${pubDomain}"
                        "https://matrix.${pubDomain}/_matrix/client/versions"
                        "https://element.${pubDomain}"
                        "https://nix-cache.${pubDomain}/nix-cache-info"
                        "https://pds.${pubDomain}/xrpc/_health"
                        "https://paseo-relay.${pubDomain}/health"
                        "https://paseo-relay.${pubDomain}/ready"
                        "https://slop.${pubDomain}"
                        "https://hass.${pubDomain}"
                        "https://jackflix.${pubDomain}"
                        "https://photos.${pubDomain}"
                        "https://gib.${pubDomain}"
                        "https://${lib.my.c.as211024.domain}/geofeed.csv"
                        "https://mail.${pubDomain}"
                      ];
                    };
                    tls = {
                      module = "tcp_tls";
                      scrapeInterval = "60s";
                      targets = [
                        "matrix.${pubDomain}:8448"
                        "mail.${pubDomain}:993"
                        "s3.${pubDomain}:443"
                      ];
                    };
                    smtp = {
                      module = "smtp_starttls";
                      scrapeInterval = "60s";
                      targets = [
                        "mail.${pubDomain}:25"
                        "mail.${pubDomain}:587"
                      ];
                    };
                    dns-recursive = {
                      module = "dns_recursive";
                      scrapeInterval = "30s";
                      targets = [
                        "${allAssignments.estuary.base.ipv4.address}:53"
                      ];
                    };
                    dns-auth = {
                      module = "dns_auth_colony";
                      scrapeInterval = "30s";
                      targets = [
                        "${allAssignments.estuary.base.ipv4.address}:5353"
                        "${allAssignments.estuary.mesh.ipv4.address}:53"
                      ];
                    };
                    icmp = {
                      module = "icmp";
                      scrapeInterval = "30s";
                      targets = [
                        {
                          target = net.cidr.host 0 prefixes.mail.v4;
                          labels.target_name = "mail-vm";
                        }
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
              };
              extraTargets = [
                {
                  job = "grafana";
                  port = grafanaPort;
                  address = "127.0.0.1";
                }
              ];
            };

            firewall = {
              extraRules =
              let
                aa = allAssignments;
              in
              ''
                table inet filter {
                  chain input {
                    ${matchSaddr aa.middleman.internal "tcp dport ${toString grafanaPort} accept"}
                    ${matchSaddr [ aa.middleman.internal (lib.my.c.monitoring.sites.home.scraper aa) aa.britway.mesh ] "tcp dport ${toString vmPort} accept"}
                  }
                }
              '';
            };
          };

          systemd = {
            network.networks."80-container-host0" = networkdAssignment "host0" assignments.internal;
          };

          services = {
            victoriametrics = {
              enable = true;
              listenAddress = ":${toString vmPort}";
              retentionPeriod = "1y";
              basicAuthUsername = "metrics";
              basicAuthPasswordFile = config.age.secrets."heimdall/ingest-password.txt".path;
              extraOptions = [
                "-selfScrapeInterval=15s"
                # Only listens on IPv4 otherwise
                "-enableTCP6"
              ];
            };

            grafana = {
              enable = true;

              settings = {
                server = {
                  http_addr = "0.0.0.0";
                  http_port = grafanaPort;
                  domain = "graphs.${pubDomain}";
                  root_url = "https://graphs.${pubDomain}";
                };

                security = {
                  secret_key = "$__file{${config.age.secrets."heimdall/grafana-secret-key.txt".path}}";
                  cookie_secure = true;
                };

                analytics = {
                  reporting_enabled = false;
                  check_for_updates = false;
                  check_for_plugin_updates = false;
                };

                auth = {
                  disable_login_form = true;
                };

                "auth.generic_oauth" = {
                  enabled = true;
                  name = "Pocket ID";
                  allow_sign_up = true;
                  auto_login = true;
                  client_id = "grafana";
                  client_secret = "$__file{${config.age.secrets."heimdall/grafana-oidc-secret.txt".path}}";
                  scopes = "openid profile email groups offline_access";
                  auth_url = "https://id.${pubDomain}/authorize";
                  token_url = "https://id.${pubDomain}/api/oidc/token";
                  api_url = "https://id.${pubDomain}/api/oidc/userinfo";
                  signout_redirect_url = "https://id.${pubDomain}/api/oidc/end-session";
                  use_pkce = true;
                  use_refresh_token = true;
                  role_attribute_path = "contains(groups[*], 'admins') && 'GrafanaAdmin' || 'Viewer'";
                  allow_assign_grafana_admin = true;
                };

                metrics = {
                  enabled = true;
                };

                dashboards = {
                  default_home_dashboard_path = "${dashboards.custom}/overview.json";
                };
              };

              provision = {
                enable = true;

                datasources.settings = {
                  apiVersion = 1;
                  datasources = [
                    {
                      name = "VictoriaMetrics";
                      uid = "victoriametrics";
                      type = "prometheus";
                      access = "proxy";
                      url = "http://127.0.0.1:${toString vmPort}";
                      isDefault = true;
                      basicAuth = true;
                      basicAuthUser = "metrics";
                      secureJsonData = {
                        basicAuthPassword = "$__file{${config.age.secrets."heimdall/ingest-password.txt".path}}";
                      };
                      jsonData = {
                        timeInterval = "15s";
                        prometheusType = "Prometheus";
                      };
                    }
                  ];
                };

                dashboards.settings = {
                  apiVersion = 1;
                  providers = [
                    {
                      name = "standard";
                      folder = "Standard";
                      type = "file";
                      disableDeletion = false;
                      allowUiUpdates = false;
                      options = {
                        path = dashboards.standard;
                      };
                    }
                    {
                      name = "custom";
                      folder = "Custom";
                      type = "file";
                      disableDeletion = false;
                      allowUiUpdates = false;
                      options = {
                        path = dashboards.custom;
                      };
                    }
                  ];
                };
              };
            };
          };
        }
      ];
    };
  };
}
