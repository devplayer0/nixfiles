{ lib, ... }:
let
  inherit (builtins) mapAttrs;
  inherit (lib) mkMerge mkDefault;
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.colony) domain prefixes firewallForwards;
  inherit (lib.my.c.nginx) baseHttpConfig proxyHeaders;
in
{
  nixos.systems.git = {
    system = "x86_64-linux";
    nixpkgs = "mine";

    assignments = {
      routing = {
        name = "git-vm-routing";
        inherit domain;
        ipv4.address = net.cidr.host 4 prefixes.vms.v4;
      };
      internal = {
        name = "git-vm";
        inherit domain;
        ipv4 = {
          address = net.cidr.host 0 prefixes.vip3;
          mask = 32;
          gateway = null;
          genPTR = false;
        };
        ipv6 = {
          iid = "::4";
          address = net.cidr.host 4 prefixes.vms.v6;
        };
      };
    };

    configuration = { lib, pkgs, modulesPath, config, assignments, allAssignments, ... }:
      let
        inherit (lib) mkMerge;
        inherit (lib.my) networkdAssignment;

        podmanSubnet = "10.88.0.0/16";
      in
      {
        imports = [
          "${modulesPath}/profiles/qemu-guest.nix"

          ./gitea.nix
          ./gitea-actions.nix
        ];

        config = mkMerge [
          {
            boot = {
              kernelParams = [ "console=ttyS0,115200n8" ];
            };

            fileSystems = {
              "/boot" = {
                device = "/dev/disk/by-label/ESP";
                fsType = "vfat";
              };
              "/nix" = {
                device = "/dev/disk/by-label/nix";
                fsType = "ext4";
              };
              "/persist" = {
                device = "/dev/disk/by-label/persist";
                fsType = "ext4";
                neededForBoot = true;
              };

              "/var/lib/containers" = {
                device = "/dev/disk/by-label/oci";
                fsType = "xfs";
                options = [ "pquota" ];
              };
            };

            users = {
              users = {
                nginx.extraGroups = [
                  "acme"
                  config.users.groups.anubis.name
                ];
              };
            };

            security.acme = {
              acceptTerms = true;
              defaults = {
                email = "dev@nul.ie";
                server = "https://acme-v02.api.letsencrypt.org/directory";
                reloadServices = [ "nginx" ];
                dnsResolver = "8.8.8.8";
              };
              certs = {
                "${pubDomain}" = {
                  extraDomainNames = [
                    "*.${pubDomain}"
                  ];
                  dnsProvider = "cloudflare";
                  environmentFile = config.age.secrets."middleman/cloudflare-credentials.conf".path;
                };
              };
            };

            services = {
              fstrim = lib.my.c.colony.fstrimConfig;
              netdata.enable = true;

              anubis.instances.gitea = {
                settings = {
                  TARGET = "http://127.0.0.1:3000";
                  REDIRECT_DOMAINS = "git.${pubDomain}";
                  SERVE_ROBOTS_TXT = true;
                  WEBMASTER_EMAIL = "dev@${pubDomain}";
                };
                policy = {
                  # Put DENY rules first so known AI/cloud scrapers are rejected even on
                  # heavy routes, then funnel all challenged routes through ONE single
                  # challenge threshold: Anubis binds its cookie to the matching rule's
                  # hash and clears the cookie on a mismatch, so multiple CHALLENGE rules
                  # on the same host cause open tabs (e.g. PRs + CI log polling) to
                  # wipe each other's cookies.
                  useDefaultBotRules = false;
                  extraBots = [
                    { import = "(data)/bots/_deny-pathological.yaml"; }
                    { import = "(data)/bots/aggressive-brazilian-scrapers.yaml"; }
                    { import = "(data)/common/domain-fronting.yaml"; }
                    { import = "(data)/meta/ai-block-aggressive.yaml"; }
                    { import = "(data)/crawlers/xai.yaml"; }
                    { import = "(data)/common/keep-internet-working.yaml"; }
                    {
                      name = "weigh-gitea-archives";
                      path_regex = "^/(?:api/v1/repos/)?[^/]+/[^/]+/archive/";
                      action = "WEIGH";
                      weight.adjust = 10;
                    }
                    {
                      name = "weigh-gitea-heavy-routes";
                      path_regex = "^/[^/]+/[^/]+/(blame|commits|commit|src/commit|actions|search|graph|compare)(/|$)";
                      action = "WEIGH";
                      weight.adjust = 10;
                    }
                    {
                      name = "generic-browser";
                      user_agent_regex = "Mozilla|Opera";
                      action = "WEIGH";
                      weight.adjust = 10;
                    }
                  ];
                  settings = {
                    dnsbl = false;
                    status_codes = {
                      CHALLENGE = 200;
                      DENY = 200;
                    };
                    store = {
                      backend = "memory";
                      parameters = { };
                    };
                    thresholds = [
                      {
                        name = "minimal-suspicion";
                        expression = "weight <= 0";
                        action = "ALLOW";
                      }
                      {
                        name = "challenge";
                        expression = "weight > 0";
                        action = "CHALLENGE";
                        challenge = {
                          algorithm = "fast";
                          difficulty = 4;
                        };
                      }
                    ];
                  };
                };
              };

              nginx = {
                enable = true;
                enableReload = true;

                logError = "stderr info";
                recommendedTlsSettings = true;
                clientMaxBodySize = "0";
                serverTokens = true;

                # Based on recommended*Settings, but probably better to be explicit about these
                appendHttpConfig = ''
                  ${baseHttpConfig}

                  # caching
                  proxy_cache_path /var/cache/nginx levels=1:2 keys_zone=CACHE:10m inactive=7d max_size=512m;

                  # Concurrency caps on expensive git-spawning routes: both per-IP and global
                  # (a constant key catches rotating-IP scraper waves).
                  limit_conn_zone "1" zone=git_heavy_global:1m;
                  limit_conn_zone $binary_remote_addr zone=git_heavy_ip:10m;
                  limit_conn_status 429;
                '';

                virtualHosts =
                let
                  giteaTarget = "http://127.0.0.1:3000";
                  anubisTarget = "http://unix:${config.services.anubis.instances.gitea.settings.BIND}";
                  heavyLimit = ''
                    limit_conn git_heavy_global 12;
                    limit_conn git_heavy_ip 4;
                  '';

                  hosts = {
                    "_" = {
                      default = true;
                      forceSSL = true;
                      onlySSL = false;
                      locations = {
                        "/".root = "${pkgs.nginx}/html";
                      };
                    };

                    "git.${pubDomain}" = {
                      locations = {
                        # API archive downloads still go through Anubis and the heavy-route cap.
                        "~ ^/api/v1/repos/[^/]+/[^/]+/archive/" = {
                          proxyPass = anubisTarget;
                          extraConfig = heavyLimit;
                        };

                        # Programmatic endpoints bypass Anubis: REST/Actions/Packages APIs,
                        # OCI registry, release attachments, OIDC callback, Git smart HTTP & LFS.
                        "/api/".proxyPass = giteaTarget;
                        "^~ /v2/".proxyPass = giteaTarget;
                        "^~ /attachments/".proxyPass = giteaTarget;
                        "^~ /user/oauth2/".proxyPass = giteaTarget;
                        "~ ^/(?!api/|v2/|user/|attachments/)[^/]+/[^/]+/(info/refs|git-upload-pack|git-receive-pack|info/lfs(/.*)?|releases/download/.*)$" = {
                          proxyPass = giteaTarget;
                          extraConfig = ''
                            # Large clones and pushes (e.g. nixpkgs) can exceed the global 60s timeout while packing.
                            proxy_read_timeout 10m;
                            proxy_send_timeout 10m;
                          '';
                        };

                        # Expensive web endpoints (archives, blame, commit trees, Actions UI, search)
                        # go through Anubis with global + per-IP concurrency caps.
                        "~ ^/(?!api/|v2/|user/|attachments/)[^/]+/[^/]+/(archive|blame|commits|commit|src/commit|actions|search|graph|compare)(/|$)" = {
                          proxyPass = anubisTarget;
                          extraConfig = heavyLimit;
                        };

                        "/".proxyPass = anubisTarget;
                      };
                    };
                  };

                  defaultsFor = mapAttrs (n: _: {
                    onlySSL = mkDefault true;
                    useACMEHost = mkDefault pubDomain;
                    kTLS = mkDefault true;
                    http2 = mkDefault true;
                  });
                in
                mkMerge [
                  hosts
                  (defaultsFor hosts)
                ];
              };
            };

            virtualisation = {
              podman = {
                enable = true;
              };
              oci-containers = {
                backend = "podman";
              };
              containers.containersConf.settings.network.default_subnet = podmanSubnet;
            };

            systemd.services.nginx.after = [ "anubis-gitea.service" ];

            systemd.network = {
              links = {
                "10-vms" = {
                  matchConfig.MACAddress = "52:54:00:75:78:a8";
                  linkConfig.Name = "vms";
                };
              };

              networks = {
                "80-vms" = mkMerge [
                  (networkdAssignment "vms" assignments.routing)
                  (networkdAssignment "vms" assignments.internal)
                ];
              };
            };

            my = {
              network.bbr = true;

              secrets = {
                key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIP+KINpHLMduBuW96JzfSRDLUzkI+XaCBghu5/wHiW5R";
                files = {
                  "middleman/cloudflare-credentials.conf" = {
                    owner = "acme";
                    group = "acme";
                  };
                };
              };
              server.enable = true;

              firewall = {
                tcp.allowed = [ 19999 "http" "https" ];
                nat.forwardPorts."${allAssignments.estuary.internal.ipv4.address}" = firewallForwards allAssignments;
                extraRules = ''
                  table inet filter {
                    chain forward {
                      ip saddr ${podmanSubnet} accept
                    }
                  }
                '';
              };
            };
          }
        ];
      };
  };
}
