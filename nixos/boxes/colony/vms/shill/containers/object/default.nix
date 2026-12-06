{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.colony) domain prefixes s3Keys;
in
{
  nixos.systems.object = { config, ... }: {
    system = "x86_64-linux";
    nixpkgs = "mine";
    rendered = config.configuration.config.my.asContainer;

    assignments = {
      internal = {
        name = "object-ctr";
        inherit domain;
        ipv4.address = net.cidr.host 7 prefixes.ctrs.v4;
        ipv6 = {
          iid = "::7";
          address = net.cidr.host 7 prefixes.ctrs.v6;
        };
      };
    };

    configuration = { lib, pkgs, inputs, config, assignments, ... }:
    let
      inherit (lib) mkMerge mkIf mkForce;
      inherit (config.my.user.homeConfig.lib.file) mkOutOfStoreSymlink;
      inherit (lib.my) networkdAssignment;
      inherit (lib.my.c.ids) uids gids;

      garageAdminPort = 3903;

      garageSetup = pkgs.writers.writePython3 "garage-setup" { }
        (builtins.readFile ./garage-setup.py);

      garageSpec = pkgs.writeText "garage-setup.json" (builtins.toJSON {
        layout = {
          zone = "colony";
          capacity = 512 * 1000 * 1000 * 1000;
        };
        buckets = [
          { name = "gitea"; }
          { name = "mastodon"; website = true; }
          { name = "pds"; }
        ];
        keys = [
          {
            name = "gitea";
            id = s3Keys.gitea;
            secretKey = null;
            buckets = [ "gitea" ];
          }
          {
            name = "mastodon";
            id = s3Keys.mastodon;
            secretKey = null;
            buckets = [ "mastodon" ];
          }
          {
            name = "pds";
            id = s3Keys.pds;
            secretKey = "PDS_BLOBSTORE_S3_SECRET_ACCESS_KEY";
            buckets = [ "pds" ];
          }
        ];
      });

      # TODO: Migrate the object store and remove this MinIO compatibility pin (and `nixpkgs-26-05`).
      minioPkgs = import inputs.nixpkgs-26-05 {
        inherit (pkgs.stdenv.hostPlatform) system;
        config.permittedInsecurePackages = [ "minio-2025-10-15T17-29-55Z" ];
      };
      # 26.11+ reserves services.minio for its removed-option diagnostic.
      minioModule = import "${inputs.nixpkgs-26-05}/nixos/modules/services/web-servers/minio.nix" {
        inherit lib;
        pkgs = minioPkgs;
        config = config // { services = config.services // { minio = config.my.minio; }; };
      };
    in
    {
      options.my.minio = minioModule.options.services.minio;
      config = mkMerge [
        minioModule.config
        {
          fileSystems = {
            "/var/lib/harmonia" = {
              device = "/mnt/nix-cache";
              options = [ "bind" ];
              fsType = "none";
            };
          };

          my = {
            deploy.enable = false;
            server.enable = true;

            monitoring.extraTargets = [
              {
                job = "garage";
                port = garageAdminPort;
              }
            ];

            minio = {
              # Stopped after cutting over to Garage; kept intact for the rollback window.
              enable = false;
              region = "eu-central-1";
              browser = true;
              rootCredentialsFile = config.age.secrets."object/minio.env".path;
              dataDir = [ "/mnt/minio" ];
            };

            tmproot.persistence.config.directories = mkIf (config.my.minio.enable && config.my.tmproot.persistence.dir != null) [
              {
                directory = config.my.minio.configDir;
                user = "minio";
                group = "minio";
              }
            ];

            secrets = {
              key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFdHbZErWLmTPO/aEWB1Fup/aGMf31Un5Wk66FJwTz/8";
              files = {
                "object/minio.env" = {};
                "object/minio-client-config.json" = {
                  owner = config.my.user.config.name;
                  group = config.my.user.config.group;
                };
                "object/garage.env" = {};
                # Shared with `git` and `toot` for Garage access keys
                "gitea/s3.txt" = {};
                "toot/s3-secret-key.txt" = {};
                "toot/pds-s3.env" = {};
                "nix-cache.key" = {};
                "object/hedgedoc.env" = {};
                "object/wastebin.env" = {};
              };
            };

            firewall = {
              tcp.allowed = [
                9000 9001
                3900 3902 garageAdminPort
                5000
                config.services.hedgedoc.settings.port
                8088
              ];
            };

            user.homeConfig = {
              home.file.".mc/config.json".source = mkOutOfStoreSymlink config.age.secrets."object/minio-client-config.json".path;
            };
          };

          users = {
            users = {
              garage = {
                uid = uids.garage;
                isSystemUser = true;
                group = "garage";
              };
              harmonia = {
                isSystemUser = true;
                group = "harmonia";
                shell = pkgs.bashInteractive;
                openssh.authorizedKeys.keyFiles = [
                  lib.my.c.sshKeyFiles.harmonia
                  lib.my.c.sshKeyFiles.me
                ];
              };
            };
            groups = {
              garage = {
                gid = gids.garage;
              };
              harmonia = { };
            };
          };

          systemd = {
            tmpfiles.rules = [
              "d /mnt/garage/meta 0750 garage garage -"
              "d /mnt/garage/data 0750 garage garage -"
            ];

            network.networks."80-container-host0" = networkdAssignment "host0" assignments.internal;

            services = {
              garage.serviceConfig = {
                User = "garage";
                Group = "garage";
                DynamicUser = mkForce false;
              };

              garage-setup = {
                description = "Provision Garage layout, buckets and access keys";
                requires = [ "garage.service" ];
                after = [ "garage.service" ];
                wantedBy = [ "multi-user.target" ];
                serviceConfig = {
                  Type = "oneshot";
                  RemainAfterExit = true;
                  ExecStart = "${garageSetup} ${garageSpec} http://127.0.0.1:${toString garageAdminPort}";
                  DynamicUser = true;
                  LoadCredential = [
                    "garage-env:${config.age.secrets."object/garage.env".path}"
                    "key-gitea:${config.age.secrets."gitea/s3.txt".path}"
                    "key-mastodon:${config.age.secrets."toot/s3-secret-key.txt".path}"
                    "key-pds:${config.age.secrets."toot/pds-s3.env".path}"
                  ];

                  CapabilityBoundingSet = "";
                  NoNewPrivileges = true;
                  PrivateDevices = true;
                  PrivateTmp = true;
                  ProtectHome = true;
                  ProtectSystem = "strict";
                  RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
                };
              };

              minio = mkIf config.my.minio.enable {
                environment = {
                  MINIO_ROOT_USER = "minioadmin";
                  MINIO_DOMAIN = "s3.nul.ie";
                  MINIO_SERVER_URL = "https://s3.nul.ie";
                  MINIO_BROWSER_REDIRECT_URL = "https://minio.nul.ie";
                };
              };

              harmonia-dev = {
                # environment.RUST_LOG = mkForce "trace";
                # serviceConfig = {
                #   StateDirectory = "harmonia";
                #   DynamicUser = mkForce false;
                # };
              };
              harmonia-daemon = {
                # environment.RUST_LOG = mkForce "trace";
                preStart = ''
                  ${config.nix.package}/bin/nix store info --store /var/lib/harmonia
                '';
                serviceConfig = {
                  User = "harmonia";
                  Group = "harmonia";
                  StateDirectory = "harmonia";
                  DynamicUser = mkForce false;
                };
              };
            };
          };

          environment.systemPackages = [ minioPkgs.minio-client ];

          services = {
            garage = {
              enable = true;
              package = pkgs.garage_2;
              environmentFile = config.age.secrets."object/garage.env".path;
              settings = {
                metadata_dir = "/mnt/garage/meta";
                data_dir = "/mnt/garage/data";
                db_engine = "lmdb";
                metadata_fsync = true;
                metadata_auto_snapshot_interval = "6h";
                replication_factor = 1;

                rpc_bind_addr = "127.0.0.1:3901";
                rpc_public_addr = "127.0.0.1:3901";

                s3_api = {
                  s3_region = "eu-central-1";
                  api_bind_addr = "[::]:3900";
                  root_domain = ".s3.${pubDomain}";
                };

                s3_web = {
                  bind_addr = "[::]:3902";
                  root_domain = ".s3.${pubDomain}";
                };

                admin = {
                  api_bind_addr = "[::]:${toString garageAdminPort}";
                };
              };
            };

            # `slop build` on `palace` pushes into Harmonia's store
            slop-broker-cache = {
              enable = true;
              user = "harmonia";
              store = "/var/lib/harmonia";
              # As `ci/push-to-cache.sh` does; `harmonia-dev`'s runtime directory
              home = "/run/harmonia";
              brokerKeys = [
                "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJMx9rrKaPGFnwdvdEKCHyonMjWi/kDWMkbZkSEHijhp slop-broker cache (palace)"
              ];
            };

            harmonia-dev = {
              daemon = {
                enable = true;
                storeDir = "/nix/store";
                dbPath = "/var/lib/harmonia/nix/var/nix/db/db.sqlite";
              };
              cache = {
                enable = true;
                signKeyPaths = [ config.age.secrets."nix-cache.key".path ];
                settings = {
                  priority = 30;
                  virtual_nix_store = "/nix/store";
                  real_nix_store = "/var/lib/harmonia/nix/store";
                };
              };
            };

            hedgedoc = {
              enable = true;
              environmentFile = config.age.secrets."object/hedgedoc.env".path;
              settings = {
                domain = "md.${pubDomain}";
                protocolUseSSL = true;
                db = {
                  dialect = "postgresql";
                  username = "hedgedoc";
                  database = "hedgedoc";
                  host = "colony-psql";
                };
                host = "::";
                allowAnonymous = false;
                allowAnonymousEdits = true;
                email = true;
                allowEmailRegister = false;
              };
            };

            wastebin = {
              enable = true;
              settings = {
                WASTEBIN_MAX_BODY_SIZE = 67108864; # 16 MiB
                WASTEBIN_PASSWORD_SALT = "TeGhaemeer0Siez3";
              };
              secretFile = config.age.secrets."object/wastebin.env".path;
            };
          };
        }
        (mkIf config.my.build.isDevVM {
          virtualisation = {
            forwardPorts = [
              { from = "host"; host.port = 9000; guest.port = 9000; }
              { from = "host"; host.port = 9001; guest.port = 9001; }
            ];
          };
        })
      ];
    };
  };
}
