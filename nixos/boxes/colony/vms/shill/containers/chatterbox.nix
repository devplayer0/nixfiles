{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) pubDomain;
  inherit (lib.my.c.colony) domain prefixes;
in
{
  nixos.systems.chatterbox = { config, ... }: {
    system = "x86_64-linux";
    nixpkgs = "mine";
    rendered = config.configuration.config.my.asContainer;

    assignments = {
      internal = {
        name = "chatterbox-ctr";
        inherit domain;
        ipv4.address = net.cidr.host 5 prefixes.ctrs.v4;
        ipv6 = {
          iid = "::5";
          address = net.cidr.host 5 prefixes.ctrs.v6;
        };
      };
    };

    configuration = { lib, pkgs, config, assignments, allAssignments, ... }:
    let
      inherit (lib) genAttrs mkAfter mkMerge mkIf mkForce;
      inherit (lib.my) networkdAssignment;

      synapseSecretConfig = config.age.secrets."chatterbox/synapse.yaml".path;
      synapseOidcConfig = "/run/matrix-synapse/oidc-providers.json";
      pocketIdProvider = pkgs.writeText "synapse-pocket-id.json" (builtins.toJSON {
        idp_id = "pocket-id";
        idp_name = "Pocket ID";
        issuer = "https://id.${pubDomain}";
        client_id = "matrix";
        client_secret_path = config.age.secrets."chatterbox/synapse-oidc-secret.txt".path;
        pkce_method = "always";
        scopes = [ "openid" ];
        enable_registration = false;
      });

      # Synapse merges config files at the top level, so append to the private
      # provider list before passing it to Synapse as the final config layer.
      mergeSynapseOidc = pkgs.writers.writePython3 "merge-synapse-oidc" {
        libraries = [ pkgs.python3Packages.pyyaml ];
      } ''
        import json
        import sys
        from pathlib import Path

        import yaml

        private_config, pocket_id_config, output = map(Path, sys.argv[1:])
        existing = yaml.safe_load(private_config.read_text())
        providers = existing.get("oidc_providers") or []
        providers.append(json.loads(pocket_id_config.read_text()))

        temporary = output.with_suffix(".tmp")
        temporary.write_text(json.dumps({"oidc_providers": providers}))
        temporary.replace(output)
      '';
    in
    {
      config = mkMerge [
        {
          my = {
            deploy.enable = false;
            server.enable = true;

            secrets = {
              key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGGx50oGzm5TsaB5R6f/daFPc5QNkmM15uc9/kiBxKaY";
              files = {
                "chatterbox/synapse.yaml" = {
                  owner = "matrix-synapse";
                  group = "matrix-synapse";
                };
                "chatterbox/synapse-oidc-secret.txt" = {
                  owner = "matrix-synapse";
                  group = "matrix-synapse";
                };
                "chatterbox/nul.ie.signing.key" = {
                  owner = "matrix-synapse";
                  group = "matrix-synapse";
                };
                "chatterbox/doublepuppet.yaml" = {
                  owner = "matrix-synapse";
                  group = "matrix-synapse";
                };

                "chatterbox/mautrix-whatsapp.env" = {
                  owner = "mautrix-whatsapp";
                  group = "mautrix-whatsapp";
                };
                "chatterbox/mautrix-messenger.env" = {
                  owner = "mautrix-meta-messenger";
                  group = "mautrix-meta";
                };
                "chatterbox/mautrix-instagram.env" = {
                  owner = "mautrix-meta-instagram";
                  group = "mautrix-meta";
                };
              };
            };

            firewall = {
              tcp.allowed = [ 19999 8008 8009 ];
            };
          };

          users = with lib.my.c.ids; {
            users = {
              matrix-synapse.extraGroups = [
                "mautrix-whatsapp"
              ];
            };
            groups = { };
          };

          systemd = {
            network.networks."80-container-host0" = networkdAssignment "host0" assignments.internal;
            services = {
              matrix-synapse.preStart = mkAfter ''
                ${mergeSynapseOidc} ${synapseSecretConfig} ${pocketIdProvider} ${synapseOidcConfig}
              '';
            } // (genAttrs [ "mautrix-whatsapp" "mautrix-meta-messenger" "mautrix-meta-instagram" ] (_: {
              # ffmpeg needed to convert GIFs to video
              path = with pkgs; [ ffmpeg ];
            }));
          };

          # TODO/FIXME: https://github.com/NixOS/nixpkgs/issues/336052
          nixpkgs.config.permittedInsecurePackages = [ "olm-3.2.16" ];

          services = {
            netdata.enable = true;
            matrix-synapse = {
              enable = true;
              withJemalloc = true;
              extras = [
                "oidc"
              ];

              extraConfigFiles = [ synapseSecretConfig synapseOidcConfig ];
              settings = {
                server_name = "nul.ie";
                public_baseurl = "https://matrix.nul.ie";
                web_client_location = "https://element.${pubDomain}";
                admin_contact = "dev@nul.ie";
                prescence.enabled = true;

                listeners = [
                  {
                    # Covers both IPv4 and IPv6
                    bind_addresses = [ "::" ];
                    port = 8008;
                    type = "http";
                    tls = false;
                    x_forwarded = true;
                    resources = [
                      {
                        compress = false;
                        names = [ "client" "federation" ];
                      }
                    ];
                  }
                  {
                    bind_addresses = [ "127.0.0.1" "::1" ];
                    port = 9000;
                    type = "manhole";

                    # The NixOS module has defaults for these that we need to override since they don't make sense here
                    tls = false;
                    resources = [];
                  }
                ];
                # Even public options must be in the secret file because options are only merged at the top level.
                # Let's just override the defaults in the base config to keep Nix happy
                database = {
                  name = "sqlite3";
                  args.database = "/dev/null";
                };

                #media_store_path = "/var/lib/synapse-media";
                max_upload_size = "1024M";
                dynamic_thumbnails = true;
                url_preview_enabled = true;
                url_preview_ip_range_blacklist = [
                  "127.0.0.0/8"
                  "10.0.0.0/8"
                  "172.16.0.0/12"
                  "192.168.0.0/16"
                  "100.64.0.0/10"
                  "192.0.0.0/24"
                  "169.254.0.0/16"
                  "192.88.99.0/24"
                  "198.18.0.0/15"
                  "192.0.2.0/24"
                  "198.51.100.0/24"
                  "203.0.113.0/24"
                  "224.0.0.0/4"

                  "::1/128"
                  "fe80::/10"
                  "fc00::/7"
                  "2001:db8::/32"
                  "ff00::/8"
                  "fec0::/10"
                ] ++ (with lib.my.c.colony.prefixes; [ all.v4 all.v6 ]);
                url_preview_ip_range_whitelist =
                  with allAssignments.middleman.internal;
                  [ ipv4.address ipv6.address ];

                enable_registration = false;
                allow_guest_access = false;

                signing_key_path = config.age.secrets."chatterbox/nul.ie.signing.key".path;

                app_service_config_files = [
                  "/var/lib/heisenbridge/registration.yml"
                  config.age.secrets."chatterbox/doublepuppet.yaml".path
                ];
              };

            };

            heisenbridge = {
              enable = true;
              homeserver = "http://localhost:8008";
              owner = "@dev:nul.ie";
              namespaces = {
                users = [
                  {
                    exclusive = true;
                    regex = "@irc_.*";
                  }
                ];
              };
            };

            mautrix-whatsapp = {
              enable = true;
              # package = pkgs.mautrix-whatsapp.overrideAttrs (o: rec {
              #   version = "26.05";
              #   tag = "v0.2605.0";
              #   src = pkgs.fetchFromGitHub {
              #     owner = "mautrix";
              #     repo = "whatsapp";
              #     inherit tag;
              #     hash = "sha256-WlVfGQoP9e/wl98hUJei8O2JMcOKijoEY8XuU/z69Qk=";
              #   };
              #   vendorHash = "sha256-Hi/dZHJHoTTCnxLXgbkcYzuzis4fl5kxb5wMd9fKTY8=";
              # });
              environmentFile = config.age.secrets."chatterbox/mautrix-whatsapp.env".path;
              settings = {
                database = {
                  type = "postgres";
                  uri = "$MAU_WAPP_PSQL_URI";
                };
                homeserver = {
                  address = "http://localhost:8008";
                  domain = "nul.ie";
                };
                appservice = {
                  id = "whatsapp2";
                  bot = {
                    username = "whatsapp2";
                    displayname = "WhatsApp Bridge Bot";
                  };
                  username_template = "wapp2_{{.}}";
                };
                bridge = {
                  personal_filtering_spaces = true;
                  command_prefix = "!wa";
                  permissions = {
                    "@dev:nul.ie" = "admin";
                  };
                };
                double_puppet = {
                  secrets."nul.ie" = "$MAU_WAPP_DOUBLE_PUPPET_TOKEN";
                };
                encryption = {
                  allow = true;
                  default = true;
                  require = true;
                  pickle_key = "maunium.net/go/mautrix-whatsapp";
                };
                matrix = {
                  delivery_receipts = true;
                };
                network = {
                  displayname_template = ''{{or .BusinessName .PushName .FullName .Phone "Unknown user"}} (WA)'';
                  url_previews = true;
                };
              };
            };

            # mautrix-meta.package = pkgs.mautrix-meta.overrideAttrs (o: rec {
            #   version = "26.05.1";
            #   tag = "v0.2605.1";
            #   src = pkgs.fetchFromGitHub {
            #     owner = "mautrix";
            #     repo = "meta";
            #     inherit tag;
            #     hash = "sha256-zpolDtwGulDTiojJPnkj9O0D5b4rgPYQX6A28rvuvM0=";
            #   };
            #   vendorHash = "sha256-+i45bXBhlXPXX24VMS9IJLLX+i4VPnqy5RAH4j88sTA=";
            # });
            mautrix-meta.instances = {
              messenger = {
                enable = true;
                registerToSynapse = true;
                dataDir = "mautrix-messenger";
                environmentFile = config.age.secrets."chatterbox/mautrix-messenger.env".path;
                settings = {
                  database = {
                    type = "postgres";
                    uri = "$MAU_FBM_PSQL_URI";
                  };
                  homeserver = {
                    address = "http://localhost:8008";
                    domain = "nul.ie";
                  };
                  appservice = {
                    id = "fbm2";
                    bot = {
                      username = "messenger2";
                      displayname = "Messenger Bridge Bot";
                      avatar = "mxc://maunium.net/ygtkteZsXnGJLJHRchUwYWak";
                    };
                    username_template = "fbm2_{{.}}";
                  };
                  network = {
                    mode = "messenger";
                    displayname_template = ''{{or .DisplayName .Username "Unknown user"}} (FBM)'';
                  };
                  bridge = {
                    personal_filtering_spaces = true;
                    # management_room_text.welcome = "Hello, I'm a Messenger bridge bot.";
                    command_prefix = "!fbm";
                    backfill = {
                      enabled = true;
                    };
                    permissions = {
                      "@dev:nul.ie" = "admin";
                    };
                  };
                  double_puppet = {
                    secrets."nul.ie" = "$MAU_FBM_DOUBLE_PUPPET_TOKEN";
                  };
                  encryption = {
                    allow = true;
                    default = true;
                    require = true;
                  };
                  matrix = {
                    delivery_receipts = true;
                  };
                };
              };

              instagram = {
                enable = true;
                registerToSynapse = true;
                dataDir = "mautrix-instagram";
                environmentFile = config.age.secrets."chatterbox/mautrix-instagram.env".path;
                settings = {
                  database = {
                    type = "postgres";
                    uri = "$MAU_IG_PSQL_URI";
                  };
                  homeserver = {
                    address = "http://localhost:8008";
                    domain = "nul.ie";
                  };
                  appservice = {
                    id = "instagram";
                    bot = {
                      username = "instagram";
                      displayname = "Instagram Bridge Bot";
                      avatar = "mxc://maunium.net/JxjlbZUlCPULEeHZSwleUXQv";
                    };
                    username_template = "ig_{{.}}";
                  };
                  network = {
                    mode = "instagram";
                    displayname_template = ''{{or .DisplayName .Username "Unknown user"}} (IG)'';
                  };
                  bridge = {
                    personal_filtering_spaces = true;
                    # management_room_text.welcome = "Hello, I'm an Instagram bridge bot.";
                    command_prefix = "!ig";
                    backfill = {
                      enabled = true;
                    };
                    permissions = {
                      "@dev:nul.ie" = "admin";
                      "@adzerq:nul.ie" = "user";
                    };
                  };
                  double_puppet = {
                    secrets."nul.ie" = "$MAU_IG_DOUBLE_PUPPET_TOKEN";
                  };
                  encryption = {
                    allow = true;
                    default = true;
                    require = true;
                  };
                  matrix = {
                    delivery_receipts = true;
                  };
                };
              };
            };
          };
        }
        (mkIf config.my.build.isDevVM {
          virtualisation = {
            forwardPorts = [
              { from = "host"; host.port = 8080; guest.port = 80; }
            ];
          };
        })
      ];
    };
  };
}
