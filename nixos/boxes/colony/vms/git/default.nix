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
                nginx.extraGroups = [ "acme" ];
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
                      anubis = {
                        enable = true;
                        instanceName = "gitea";
                        extraBots = [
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
                        ];
                      };

                      locations = {
                        # Internal Prometheus metrics scraped directly by `heimdall`
                        "= /metrics".return = "404";

                        # API archive downloads still go through Anubis and the heavy-route cap.
                        "~ ^/api/v1/repos/[^/]+/[^/]+/archive/" = {
                          proxyPass = giteaTarget;
                          extraConfig = heavyLimit;
                        };

                        # Programmatic endpoints bypass Anubis: REST/Actions/Packages APIs,
                        # OCI registry, release attachments, OIDC callback, Git smart HTTP & LFS.
                        "/api/" = {
                          proxyPass = giteaTarget;
                          anubis.bypass = true;
                        };
                        "^~ /v2/" = {
                          proxyPass = giteaTarget;
                          anubis.bypass = true;
                        };
                        "^~ /attachments/" = {
                          proxyPass = giteaTarget;
                          anubis.bypass = true;
                        };
                        "^~ /user/oauth2/" = {
                          proxyPass = giteaTarget;
                          anubis.bypass = true;
                        };
                        "~ ^/(?!api/|v2/|user/|attachments/)[^/]+/[^/]+/(info/refs|git-upload-pack|git-receive-pack|info/lfs(/.*)?|releases/download/.*)$" = {
                          proxyPass = giteaTarget;
                          anubis.bypass = true;
                          extraConfig = ''
                            # Large clones and pushes (e.g. nixpkgs) can exceed the global 60s timeout while packing.
                            proxy_read_timeout 10m;
                            proxy_send_timeout 10m;
                          '';
                        };

                        # Expensive web endpoints (archives, blame, commit trees, Actions UI, search)
                        # go through Anubis with global + per-IP concurrency caps.
                        "~ ^/(?!api/|v2/|user/|attachments/)[^/]+/[^/]+/(archive|blame|commits|commit|src/commit|actions|search|graph|compare)(/|$)" = {
                          proxyPass = giteaTarget;
                          extraConfig = heavyLimit;
                        };

                        "/".proxyPass = giteaTarget;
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
                tcp.allowed = [ "http" "https" ];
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
