{
  nixos.systems.palace.configuration = { lib, config, allAssignments, ... }:
  let
    inherit (lib) mapAttrs genAttrs fileContents;
    inherit (lib.my.nft) matchSaddr;
    inherit (lib.my.net.cidr) host;
    inherit (lib.my.c.home) prefixes;

    # `slop-cannon`'s vsock address; the kernel reports it for every connection from the guest
    slopCannonCid = 3;

    middleman = allAssignments.middleman.internal;
    webPort = config.services.slop-broker.web.port;
    previewPort = config.services.slop-broker.preview.port;
  in
  {
    my = {
      secrets.files = {
        "palace/slop-broker-deploy.key" = {
          owner = "root";
          mode = "0400";
        };
        # Pushes `slop build` outputs into Harmonia's store on `object`
        "palace/slop-broker-cache.key" = {
          owner = "root";
          mode = "0400";
        };
        # The approvals web app's client secret at Pocket ID
        "palace/slop-broker-oidc-secret" = {
          owner = "root";
          mode = "0400";
        };
        # The broker's age identity, a recipient of every secret (`.keys/slop-broker.pub`)
        "palace/slop-broker-age.key" = {
          owner = "root";
          mode = "0400";
        };
        "palace/slop-broker-cloudflare-token" = {
          owner = "root";
          mode = "0400";
        };
        "palace/slop-broker-ripe-credentials" = {
          owner = "root";
          mode = "0400";
        };
      };

      vms.instances.slop-cannon.qemuFlags = [ "device vhost-vsock-pci,guest-cid=${toString slopCannonCid}" ];

      firewall.extraRules = ''
        table inet filter {
          # Only `middleman`, which publishes them, may reach the web app and previews; `input` (not
          # `wan-tcp`, which ends in `return`) gets these after everything else
          chain input {
            ${matchSaddr middleman "tcp dport ${toString webPort} accept"}
            ${matchSaddr middleman "tcp dport ${toString previewPort} accept"}
          }
        }
      '';
    };

    # Reloads must leave `table bridge slop_broker` alone: flushing it would leave tunnels' TAPs on
    # their bridges unfiltered. Delete only the tables `my.firewall`'s ruleset defines.
    networking.nftables = {
      flushRuleset = false;
      extraDeletions = ''
        table inet filter
        delete table inet filter
        table inet nat
        delete table inet nat
      '';
    };

    services.slop-broker = {
      enable = true;
      timeout = "45m";
      approvers = [ config.my.user.config.name ];

      # For coding agents, wherever they run
      policies.agent.ops = {
        # Fixed read-only commands built by the broker
        query.action = "auto";
        # Running agent-written Nix at all; approvers see the commits and diff. Commits already
        # on `master` have been reviewed.
        builder = {
          action = "ask";
          leases = [ "1h" ];
          rules = [
            {
              match.on_branch = "true";
              action = "auto";
            }
          ];
        };
        deploy.action = "ask";
        # The source was reviewed for `builder`, and the cache only gets what `palace` built
        build.action = "auto";
        ssh = {
          action = "ask";
          leases = [ "5m" "1h" ];
        };
        # No more than `ssh` can do; upload leases cover a destination directory
        cp = {
          action = "ask";
          leases = [ "5m" "1h" ];
        };
        # Approvals show whether the file and its recipients match `master`; reading always asks
        secret = {
          action = "ask";
          leases = [ "5m" ];
          rules = [
            {
              match.action = "keys";
              action = "auto";
            }
          ];
        };
        dns = {
          action = "ask";
          leases = [ "5m" "1h" ];
          rules = [
            {
              match.action = "list";
              action = "auto";
            }
            # A wrong delegation hands a subdomain to someone else's nameservers
            {
              match.type = "NS";
              action = "ask";
              leases = [ ];
              confirm = "passkey";
            }
          ];
        };
        # Joining a network asks, and every grant asks again (never leased)
        net = {
          action = "ask";
          leases = [ "1h" ];
        };
        # Public names are never leased, so each one asks
        preview = {
          action = "ask";
          leases = [ "1h" ];
        };
        # Writes always ask without leases, whatever the policy says
        ripe = {
          action = "ask";
          rules = map
            (action: {
              match.action = action;
              action = "auto";
            })
            [ "get" "diff" ];
        };
      };

      # Over SSH, so it keeps working if the VM moves to another host; vsock stays as a fallback
      requesters.slop-cannon = {
        vsockCid = slopCannonCid;
        sshKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB9Pb/ALgpDkoNsR9UFJvFdrOXKj09U2Oq+mmX4/CIYL slop requester (slop-cannon)"
        ];
        policy = "agent";
      };

      # Agents on `castle` connecting over SSH
      requesters.castle = {
        sshKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINY4Znri43VCA0gJYBbO9g72OsN3xnMYbMZ79G5tAZnr slop requester (castle)"
        ];
        policy = "agent";
      };

      requesters.tower = {
        sshKeys = [
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAINtM3h6//Qbhr0yUhMNc6B4K83AFM1d39waP6PMpLUUH slop requester (tower)"
        ];
        policy = "agent";
      };

      # Answering requests from `castle` over SSH
      sshApprovers.castle = [ "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAnv2y4uuABxHtk2iXhKe67W8jRIJcLrDVt9/LQaG14l slop approver (castle)" ];

      ssh = {
        enable = true;
        keyFile = config.age.secrets."palace/slop-broker-deploy.key".path;
      };
      deploy = {
        enable = true;
        builder = {
          hostname = allAssignments.nix-meister.untrusted.ipv4.address;
          sshOpts = [ "-p" "22" ];
        };
      };
      cache = {
        enable = true;
        hostname = "object-ctr.${lib.my.c.colony.domain}";
        user = "harmonia";
        keyFile = config.age.secrets."palace/slop-broker-cache.key".path;
      };

      # Checked against `master`'s `secrets.nix`, which only people can push to
      secrets = {
        enable = true;
        identityFile = config.age.secrets."palace/slop-broker-age.key".path;
        names = mapAttrs (_: fileContents) lib.my.c.ageKeyFiles;
      };

      # Records in the Cloudflare zones, beyond what Nix config manages. Agents may delegate
      # subdomains (`NS`), but the policy makes each one need a passkey.
      dns = {
        enable = true;
        providers.cloudflare.tokenFile = config.age.secrets."palace/slop-broker-cloudflare-token".path;
        zones = genAttrs [ "nul.ie" "ckos.ie" "hentai.engineer" ] (_: {
          provider = "cloudflare";
          denyTypes = [ "MX" "SOA" ];
        });
      };

      # The credentials file is `<key ID>:<key>`
      ripe = {
        enable = true;
        maintainers.DEVPLAYER0-MNT = {
          apiKeyFile = config.age.secrets."palace/slop-broker-ripe-credentials".path;
          expires = "2027-12-01";
        };
      };

      # Tunnels into home LANs, over the requests' own connections. Each network's pool is a small
      # static range clear of the routers' DHCP pools and reservations.
      net = {
        enable = true;
        networks = {
          lo = {
            bridge = "lan-lo";
            ipv4 = {
              subnet = prefixes.lo.v4;
              pool = "${host 64 prefixes.lo.v4}-${host 79 prefixes.lo.v4}";
            };
            ipv6 = {
              subnet = prefixes.lo.v6;
              # `::a:0` to `::a:f`
              pool = "${host (65536*10) prefixes.lo.v6}-${host (65536*10+15) prefixes.lo.v6}";
            };
          };
          core = {
            bridge = "lan-core";
            ipv4 = {
              subnet = prefixes.core.v4;
              pool = "${host 64 prefixes.core.v4}-${host 79 prefixes.core.v4}";
            };
          };
        };
      };

      # Dev servers in agents' boxes on `*.slop.nul.ie`, published by `middleman`, and behind its
      # single sign-on on `*.sso.slop.nul.ie`. The broker strips oauth2-proxy's cookies.
      preview = {
        enable = true;
        address = "::";
        domain = "slop.${lib.my.c.pubDomain}";
        ssoDomain = "sso.slop.${lib.my.c.pubDomain}";
        # Hosts `middleman` serves itself, or the SSO domain's own name
        reservedNames = [ "approve" "sso" ];
      };

      # `approve.slop.nul.ie`, published by `middleman`; approvers sign in with Pocket ID
      web = {
        enable = true;
        address = "::";
        url = "https://approve.slop.${lib.my.c.pubDomain}";
        issuer = "https://id.${lib.my.c.pubDomain}";
        clientSecretFile = config.age.secrets."palace/slop-broker-oidc-secret".path;
      };
    };
  };
}
