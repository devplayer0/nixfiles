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

      dashboardsDir = import ./dashboards.nix { inherit pkgs; };
      vmPort = 8428;
      grafanaPort = 3000;
    in
    {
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
              scraper.enable = true;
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
                    ip saddr ${aa.middleman.internal.ipv4.address} tcp dport ${toString grafanaPort} accept
                    ip6 saddr ${aa.middleman.internal.ipv6.address} tcp dport ${toString grafanaPort} accept

                    ip saddr { ${aa.middleman.internal.ipv4.address}, ${aa.sfh.hi.ipv4.address}, ${aa.britway.as211024.ipv4.address} } tcp dport ${toString vmPort} accept
                    ip6 saddr { ${aa.middleman.internal.ipv6.address}, ${aa.sfh.hi.ipv6.address}, ${aa.britway.as211024.ipv6.address} } tcp dport ${toString vmPort} accept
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
                      disableDeletion = true;
                      allowUiUpdates = false;
                      options = {
                        path = dashboardsDir;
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
