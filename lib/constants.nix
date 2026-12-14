{ lib }:
let
  inherit (lib) attrValues concatMap concatStringsSep range;
in
rec {
  # See https://github.com/NixOS/nixpkgs/blob/master/nixos/modules/misc/ids.nix
  ids = {
    uids = {
      matrix-syncv3 = 400;
      gitea-runner = 401;
      jellyseerr = 402;
      kea = 404;
      keepalived_script = 405;
      photoprism = 406;
      copyparty = 408;
      garage = 409;
      slop-cannon = 1001;
    };
    gids = {
      matrix-syncv3 = 400;
      gitea-runner = 401;
      jellyseerr = 402;
      kea = 404;
      keepalived_script = 405;
      photoprism = 406;
      adbusers = 407;
      copyparty = 408;
      garage = 409;
      slop-cannon = 1001;
    };
  };

  kernel = {
    lts = pkgs: pkgs.linuxKernel.packages.linux_6_18;
    latest = pkgs: pkgs.linuxKernel.packages.linux_7_3;
  };

  nginx = rec {
    proxyHeaders = ''
      # Setting any proxy_header in a child (e.g. location) will nuke the parents...
      proxy_set_header X-Origin-URI $request_uri;
      proxy_set_header Host $host;
      proxy_set_header X-Host $http_host;
      proxy_set_header X-Forwarded-Host $http_host;
      proxy_set_header X-Forwarded-Server $host;
      proxy_set_header X-Real-IP $remote_addr;
      proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
      proxy_set_header X-Forwarded-Proto $scheme;
      proxy_set_header X-Forwarded-Protocol $scheme;
      proxy_set_header X-Scheme $scheme;
    '';
    baseHttpConfig = ''
      # NixOS provides a logrotate config that auto-compresses :)
      log_format main
        '$remote_addr - $remote_user [$time_local] $scheme "$host" "$request" $status $body_bytes_sent "$http_referer" "$http_user_agent"';
      access_log /var/log/nginx/access.log main;

      # optimisation
      sendfile on;
      tcp_nopush on;
      tcp_nodelay on;
      keepalive_timeout 65;

      # gzip
      gzip on;
      gzip_proxied any;
      gzip_comp_level 5;
      gzip_types
        application/atom+xml
        application/javascript
        application/json
        application/xml
        application/xml+rss
        image/svg+xml
        text/css
        text/javascript
        text/plain
        text/xml;
      gzip_vary on;

      # proxying
      proxy_buffering off;
      proxy_redirect off;
      proxy_connect_timeout 60s;
      proxy_read_timeout 60s;
      proxy_send_timeout 60s;
      proxy_http_version 1.1;

      ${proxyHeaders}
    '';
  };

  networkd = {
    noL3 = {
      LinkLocalAddressing = "no";
      DHCP = "no";
      LLDP = false;
      EmitLLDP = false;
      IPv6AcceptRA = false;
    };
  };

  nix = {
    cache = rec {
      substituters = [
        "https://nix-cache.${pubDomain}"
        "https://cache.numtide.com"
        "https://nix-community.cachix.org"
      ];
      keys = [
        "nix-cache.nul.ie-1:BzH5yMfF4HbzY1C977XzOxoPhEc9Zbu39ftPkUbH+m4="
        "niks3.numtide.com-1:DTx8wZduET09hRmMtKdQDxNNthLQETkc/yaX7M4qK0g="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
      conf = ''
        extra-substituters = ${concatStringsSep " " substituters}
        extra-trusted-public-keys = ${concatStringsSep " " keys}
      '';
    };

    # Determinate-specific settings enabling its performance features. Only understood by the
    # Determinate Nix binary, so they must not be emitted for a base-Nix package.
    determinateSettings = {
      lazy-trees = true;
      eval-cores = 0;
    };
  };

  pubDomain = "nul.ie";
  colony = rec {
    domain = "ams1.int.${pubDomain}";
    pubV4 = "94.142.240.44";
    prefixes = with lib.my.net.cidr; rec {
      all = {
        v4 = "10.100.0.0/16";
        v6 = "2a0e:97c0:4d2:10::/60";
      };
      base = {
        v4 = subnet 8 0 all.v4;
        v6 = subnet 4 0 all.v6;
      };
      vms = {
        v4 = subnet 8 1 all.v4;
        v6 = subnet 4 1 all.v6;
      };
      ctrs = {
        v4 = subnet 8 2 all.v4;
        v6 = subnet 4 2 all.v6;
      };
      oci = {
        v4 = subnet 8 3 all.v4;
        v6 = subnet 4 3 all.v6;
      };
      qclk = {
        v4 = subnet 8 4 all.v4;
      };

      p2pTunnels = {
        v4 = subnet 8 5 all.v4;
      };
      hillcrest = {
        v4 = subnet 6 0 p2pTunnels.v4;
      };
      john-valorant = {
        v4 = subnet 6 1 p2pTunnels.v4;
      };

      cust = {
        v4 = subnet 8 100 all.v4; # single ip for routing only
        v6 = "2a0e:97c0:4d2:2000::/56";
      };
      mail = {
        v4 = "94.142.241.227/32";
        v6 = subnet 8 0 cust.v6;
      };
      darts = {
        v4 = "94.142.242.255/32";
        v6 = subnet 8 1 cust.v6;
      };
      jam = {
        v4 = subnet 8 4 cust.v4;
        v6 = subnet 8 2 cust.v6;
      };

      vip1 = "94.142.241.224/30";
      vip2 = "94.142.242.254/31";
      vip3 = "94.142.241.117/32";

      # The routers' own addresses, public over IPv4 too
      mesh = {
        v4 = lib.my.c.as211024.blocks.v4.infra;
        v6 = "2a0e:97c0:4df::/64";
      };
      home.v6 = "2a0e:97c0:4d0::/48";
    };

    custRouting = with lib.my.net.cidr; {
      mail-vm = host 1 prefixes.cust.v4;
      darts-vm = host 2 prefixes.cust.v4;
      jam-ctr = host 3 prefixes.cust.v4;
    };

    qclk = {
      wgPort = 51821;
    };

    # Garage S3 access key IDs (public; secrets live in age files shared with `object`)
    s3Keys = {
      gitea = "GKcc388921cd7293ccb1e28ca2";
      mastodon = "GKf25f29387a505e0f8224b0a6";
      pds = "GK9b5396e7c9c1a57c52b4a974";
    };

    firewallForwards = aa: [
      {
        port = "http";
        dst = aa.middleman.internal.ipv4.address;
      }
      {
        port = "https";
        dst = aa.middleman.internal.ipv4.address;
      }
      {
        port = 8448;
        dst = aa.middleman.internal.ipv4.address;
      }

      {
        port = 25565;
        dst = aa.simpcraft-oci.internal.ipv4.address;
      }
      {
        port = 25566;
        dst = aa.simpcraft-staging-oci.internal.ipv4.address;
      }
      {
        port = 25567;
        dst = aa.kevcraft-oci.internal.ipv4.address;
      }
      {
        port = 25568;
        dst = aa.kinkcraft-oci.internal.ipv4.address;
      }
      {
        port = 25569;
        dst = aa.graeme-oci.internal.ipv4.address;
      }

      # RCON... unsafe?
      # {
      #   port = 25575;
      #   dst = aa.simpcraft-oci.internal.ipv4.address;
      # }

      {
        port = 7777;
        dst = aa.gam.internal.ipv4.address;
      }

      {
        port = 2456;
        dst = aa.valheim-oci.internal.ipv4.address;
        proto = "udp";
      }
      {
        port = 2457;
        dst = aa.valheim-oci.internal.ipv4.address;
        proto = "udp";
      }

      {
        port = 41641;
        dst = aa.waffletail.internal.ipv4.address;
        proto = "udp";
      }

      {
        port = 25565;
        dst = aa.simpcraft-oci.internal.ipv4.address;
        proto = "udp";
      }
      {
        port = 25567;
        dst = aa.kevcraft-oci.internal.ipv4.address;
        proto = "udp";
      }
      {
        port = 25568;
        dst = aa.kinkcraft-oci.internal.ipv4.address;
        proto = "udp";
      }
      {
        port = 25569;
        dst = aa.graeme-oci.internal.ipv4.address;
        proto = "udp";
      }

      {
        port = 15636;
        dst = aa.enshrouded-oci.internal.ipv4.address;
        proto = "udp";
      }
      {
        port = 15637;
        dst = aa.enshrouded-oci.internal.ipv4.address;
        proto = "udp";
      }

      {
        port = qclk.wgPort;
        dst = aa.qclk.internal.ipv4.address;
        proto = "udp";
      }

      {
        port = 7777;
        dst = aa.gam.internal.ipv4.address;
        proto = "udp";
      }
    ];

    fstrimConfig = {
      enable = true;
      # backup happens at 05:00
      interval = "04:45";
    };
  };

  home = rec {
    domain = "h.${pubDomain}";
    # Search domains advertised to clients (radvd DNSSL / kea domain-search)
    searchDomains = [ domain "dyn.${domain}" colony.domain britway.domain ];
    vlans = {
      hi = 100;
      lo = 110;
      untrusted = 120;
      wan = 130;

      # Digiweb delivers the ISP VLAN (pon-isp, 10) single-tagged at the ONT alongside the ONT's
      # own untagged management traffic. With a single ONT we trunk pon-isp (10) straight through
      # the switches to river (PPPoE runs directly on it), and the switch at the ONT edge PVIDs the
      # untagged management port onto wan-pon-ont (140). wan-pon-isp (141) is reserved for the
      # future multi-ONT case, where per-port VLAN translation on a dedicated switch swaps each
      # ONT's VLAN 10 to a distinct fabric VLAN (see docs/sites/home/switches.md).
      pon-isp = 10;
      wan-pon-ont = 140;
      wan-pon-isp = 141;
    };
    hiMTU = 9000;
    routers = [
      "river"
      "stream"
    ];
    routersPubV4 = [
      "84.203.124.128" # river: Digiweb static
      "109.255.108.121"
    ];

    prefixes = with lib.my.net.cidr; rec {
      modem = {
        v4 = "192.168.0.0/24";
      };
      ont = {
        v4 = "192.168.100.0/24";
      };
      all = {
        v4 = "192.168.64.0/18";
        v6 = "2a0e:97c0:4d0::/60";
      };
      core = {
        v4 = subnet 6 0 all.v4;
      };
      hi = {
        v4 = subnet 4 1 all.v4;
        v6 = subnet 4 1 all.v6;
        mtu = hiMTU;
      };
      lo = {
        v4 = subnet 3 1 all.v4;
        v6 = subnet 4 2 all.v6;
        mtu = 1500;
      };
      untrusted = {
        v4 = subnet 6 16 all.v4;
        v6 = subnet 4 3 all.v6;
        mtu = 1500;
      };
      inherit (colony.prefixes) mesh;
    };
    vips = with lib.my.net.cidr; {
      hi = {
        v4 = host (4*256-2) prefixes.hi.v4;
        v6 = host 65535 prefixes.hi.v6;
      };
      lo = {
        v4 = host (8*256-2) prefixes.lo.v4;
        v6 = host 65535 prefixes.lo.v6;
      };
      untrusted = {
        v4 = host 254 prefixes.untrusted.v4;
        v6 = host 65535 prefixes.untrusted.v6;
      };
      mesh = {
        v4 = host 4 prefixes.mesh.v4;
        v6 = host ((1*65536*65536*65536) + 65535) prefixes.mesh.v6;
      };
    };

    # networkConfig fragment anchoring a VLAN client's DNS on the router pair's
    # VRRP VIPs rather than the RA RDNSS. v6 addresses here are RA/token-derived,
    # so when RA is absent (e.g. v6 disabled) there is no v6 and no RDNSS at all;
    # the always-present static v4 VIP keeps name resolution working, with the v6
    # VIP as a bonus when v6 is up. Merge into the VLAN network's networkConfig.
    vlanDns = vlan: {
      DNS = [ vips.${vlan}.v4 vips.${vlan}.v6 ];
      Domains = searchDomains;
    };

    roceBootModules = [ "ib_core" "ib_uverbs" "mlx5_core" "mlx5_ib" ];
  };

  britway = {
    domain = "lon1.int.${pubDomain}";
    pubV4 = "45.76.141.188";
    prefixes = {
      vultr = {
        v6 = "2001:19f0:7402:128b::/64";
      };
      inherit (colony.prefixes) mesh;
    };
    # Need to use this IP as the source address for BGP
    assignedV6 = "2001:19f0:7402:128b:5400:04ff:feac:6e06";
  };

  britnet = {
    domain = "bhx1.int.${pubDomain}";
    pubV4 = "77.74.199.67";
    vpn = {
      port = 51820;
    };
    prefixes = with lib.my.net.cidr; rec {
      vpn = {
        v4 = "10.200.0.0/24";
        v6 = "fdfb:5ebf:6e84::/64";
      };
    };
  };

  tailscale = {
    prefix = {
      v4 = "100.64.0.0/10";
      v6 = "fd7a:115c:a1e0::/48";
    };
  };

  as211024 = rec {
    asn = 211024;
    # Our announced aggregates
    aggregates = {
      v4 = "145.11.157.0/24";
      v6 = {
        home = "2a0e:97c0:4d0::/48";
        colony = "2a0e:97c0:4d2::/48";
        internal = "2a0e:97c0:4df::/48";
      };
    };
    # Sub-blocks of `aggregates.v4`, aligned so each can grow into its neighbour
    blocks.v4 = with lib.my.net.cidr; {
      colony = subnet 2 0 aggregates.v4;
      home = subnet 3 2 aggregates.v4;
      # The routers' own addresses
      infra = subnet 4 15 aggregates.v4;
    };
    # Names for the network itself (its routers and services), per site under `<site>.<domain>`
    domain = "as211024.net";
    # Nameservers for our public zones: `estuary` on its own and its upstream's addresses (RIPE
    # needs at least two for a reverse delegation), then Hurricane Electric as a secondary
    nameservers = [ "ns.${colony.domain}" "ns2.${colony.domain}" ]
      ++ map (i: "ns${toString i}.he.net") (range 1 5);
    # Where each site is, for the geofeed (RFC 8805) at `https://<domain>/geofeed.csv`, which the RIPE
    # `inetnum` / `inet6num` objects point at (RFC 9632)
    sites = {
      ams1 = { country = "NL"; region = "NL-NH"; city = "Haarlem"; };
      dub1 = { country = "IE"; region = "IE-D"; city = "Dalkey"; };
      lon1 = { country = "GB"; region = "GB-ENG"; city = "London"; };
    };
    # Geofeed entries by site, besides the routers' own IPv4 addresses (from their `public` and
    # mesh assignments). More specific entries override the aggregates.
    geofeed = [
      { prefix = aggregates.v4; site = "dub1"; }
      { prefix = blocks.v4.colony; site = "ams1"; }
      { prefix = aggregates.v6.home; site = "dub1"; }
      { prefix = aggregates.v6.colony; site = "ams1"; }
      { prefix = aggregates.v6.internal; site = "dub1"; }
    ];
    # Our AS-set, which every RPSL export announces
    asSet = "AS211024:AS-DEVPLAYER0";
    # Boxes with `my.bgp` sessions, for tools that collect them (`update-bgp-peers`, `ripe-aut-num`)
    routers = [ "estuary" "britway" ];
    # Changes to the policy `ripe-aut-num` generates from the sessions, by neighbor ASN: an entry
    # (`name`, `group` of `upstream` / `peer` / `routeServer`, and `imports.<family>` filters)
    # adds or replaces that network's policy, and `null` drops it. For example:
    #   "64500" = { name = "Example"; group = "peer"; imports.ipv6 = "AS64500:AS-EXAMPLE"; };
    autNumOverrides = { };
    # For the `(211024, 2, site)` BGP community marking where a prefix was originated
    bgpSites = {
      colony = 1;
      home = 2;
      britway = 3;
    };
    # Mesh routers that run iBGP with each other
    ibgp = [ "estuary" "britway" ] ++ home.routers;
    # Metric for static routes over the mesh, above BIRD's kernel routes (32), so routes learned
    # over iBGP win and the statics are only a fallback
    meshStaticMetric = 1024;

    trusted = {
      v4 = [
        colony.prefixes.mesh.v4
        colony.prefixes.all.v4
        home.prefixes.all.v4
        tailscale.prefix.v4
      ];
      v6 = [
        colony.prefixes.mesh.v6
        colony.prefixes.all.v6
        home.prefixes.all.v6
        tailscale.prefix.v6
      ];
    };
    nftTrust = lib.my.nft.matchInet trusted (fam: addr: "iifname mesh ${fam} saddr ${addr} accept");
    # Our own space, which never legitimately arrives from outside the network. Leaves out
    # Tailscale's IPv4 prefix, as other networks' routers use the same shared space.
    own = {
      v4 = [
        aggregates.v4
        colony.prefixes.all.v4
        home.prefixes.all.v4
      ];
      v6 = attrValues aggregates.v6 ++ [ tailscale.prefix.v6 ];
    };
    # Route table for traffic from the routers' own addresses
    meshTable = {
      name = "mesh";
      id = asn;
    };
    # networkd fragment for the mesh interface of routers other than `estuary`: traffic from our
    # blocks (`from`: the infrastructure block and any the box routes) goes back over the mesh via
    # `estuary` (`gateway`), which announces them, rather than out of the box's own upstream.
    # Routes in `main` other than the default still win. Runs after Tailscale's rules and before
    # `main`.
    meshReplyRouting = { gateway, from ? [ ] }: {
      routes = [
        {
          Destination = "0.0.0.0/0";
          Gateway = gateway;
          Table = meshTable.name;
        }
      ];
      routingPolicyRules = concatMap (block: [
        {
          From = block;
          Table = "main";
          SuppressPrefixLength = 0;
          Priority = 32000;
        }
        {
          From = block;
          Table = meshTable.name;
          Priority = 32001;
        }
      ]) ([ blocks.v4.infra ] ++ from);
    };
    # Spoofing filter for a box's external interfaces (an nftables set or name): `nftTrust`
    # accepts mesh traffic by source, so our own sources from outside must not be forwarded onto
    # the mesh. Our own traffic does come back in from outside on its way elsewhere (home IPv6
    # leaves through `britway`), so only traffic towards the mesh is matched. Runs before the
    # `forward` chain's accepts for established connections and ICMP.
    # TODO: Drop as well as count once the counters show nothing legitimate matches
    nftAntiSpoof = ifaces: ''
      chain anti-spoof {
        type filter hook forward priority filter - 1; policy accept;
        ${lib.my.nft.matchInet own (fam: addr: "iifname ${ifaces} oifname mesh ${fam} saddr ${addr} counter")}
      }
    '';
  };

  # Non-public destinations, plus our own IPv6 prefixes (trusted across the mesh), for keeping
  # untrusted workloads to the Internet
  internalNets = rec {
    v4 = [
      "0.0.0.0/8" "10.0.0.0/8" "100.64.0.0/10" "127.0.0.0/8" "169.254.0.0/16"
      "172.16.0.0/12" "192.168.0.0/16" "224.0.0.0/4" "240.0.0.0/4"
    ];
    v6 = [
      "::/127" "::ffff:0:0/96" "fc00::/7" "fe80::/10" "ff00::/8"
    ] ++ map (p: colony.prefixes.${p}.v6) [ "home" "all" "cust" "mesh" ];
    nftReject = lib.my.nft.matchDaddr { inherit v4 v6; } "reject with icmpx admin-prohibited";
  };

  kelder = {
    groups = {
      storage = 2000;
      media = 2010;
    };

    domain = "hentai.engineer";
    ipv4MTU = 1460;
    vpn = {
      port = 51820;
    };
    prefixes = with lib.my.net.cidr; rec {
      all.v4 = "172.16.64.0/20";
      ctrs.v4 = subnet 4 0 all.v4;
    };
  };

  hillcrest = {
    vpn.port = 51822;
  };

  john-valorant = {
    vpn.port = 51823;
  };

  # Site topology and ingest endpoints consumed by `nixos/modules/monitoring`
  monitoring =
    let
      siteCodeOf = domain: lib.head (lib.splitString "." domain);
    in
    rec {
      sites = {
        colony = {
          domain = colony.domain;
          siteCode = siteCodeOf colony.domain;
          scraper = aa: aa.heimdall.internal;
          scrapeAssignments = [ "ctrs" "base" "vms" "routing" "internal" ];
        };
        home = {
          domain = home.domain;
          siteCode = "dub1";
          scraper = aa: aa.huginn.hi;
          scrapeAssignments = [ "hi" "untrusted" "internal" ];
          directRemoteWrite = true;
        };
      };
      ingestHost = "heimdall";
      ingestPasswordSecret = "heimdall/ingest-password.txt";
      directRemoteWriteUrl = aa: "http://${aa.heimdall.internal.ipv4.address}:8428/api/v1/write";
      publicRemoteWriteUrl = "https://graphs.${pubDomain}/vm/api/v1/write";
      directRemoteWriteAssignments = [ "mesh" ];
      probeEhloHost = "probe.${pubDomain}";
      internetProbeTargets = [
        { target = "1.1.1.1"; labels = { target_name = "Cloudflare IPv4"; ip_version = "4"; }; }
        { target = "8.8.8.8"; labels = { target_name = "Google IPv4"; ip_version = "4"; }; }
        { target = "2606:4700:4700::1111"; labels = { target_name = "Cloudflare IPv6"; ip_version = "6"; }; }
        { target = "2001:4860:4860::8888"; labels = { target_name = "Google IPv6"; ip_version = "6"; }; }
      ];
      # Dynamically derive AS211024 mesh probe targets from every peer's `mesh` assignment.
      meshProbeTargets = aa:
        lib.mapAttrsToList
          (name: a:
            let code = siteCodeOf a.mesh.domain; in
            {
              target = a.mesh.ipv4.address;
              labels = {
                target_name = "${name} (${code})";
                target_site = code;
              };
            })
          (lib.filterAttrs
            (name: a:
              !(lib.hasPrefix "router-" name)
              && (a ? mesh)
              && (a.mesh.ipv4.address or null) != null
              && (a.mesh.domain or "") != "")
            aa);
      # Non-mesh remote site target (`britnet` in `bhx1`), derived from its assignment domain.
      remoteSiteProbeTargets = aa:
        let code = siteCodeOf aa.britnet.allhost.domain; in
        [
          {
            target = aa.britnet.allhost.ipv4.address;
            labels = {
              target_name = "britnet (${code})";
              target_site = code;
            };
          }
        ];
      interSiteProbeTargets = aa: meshProbeTargets aa ++ remoteSiteProbeTargets aa;
      # Public edge targets for non-mesh remote boxes (e.g. `britnet`) to probe the other sites.
      publicSiteProbeTargets = aa: [
        {
          target = aa.estuary.internal.ipv4.address;
          labels = {
            target_name = "estuary (${siteCodeOf aa.estuary.mesh.domain})";
            target_site = siteCodeOf aa.estuary.mesh.domain;
          };
        }
        {
          target = aa.britway.vultr.ipv4.address;
          labels = {
            target_name = "britway (${siteCodeOf aa.britway.mesh.domain})";
            target_site = siteCodeOf aa.britway.mesh.domain;
          };
        }
        {
          target = lib.head home.routersPubV4;
          labels = {
            target_name = "river (${siteCodeOf aa.river.mesh.domain})";
            target_site = siteCodeOf aa.river.mesh.domain;
          };
        }
      ];
    };

  sshKeyFiles = {
    me = ../.keys/me.pub;
    deploy = ../.keys/deploy.pub;
    rsyncNet = ../.keys/zh2855.rsync.net.pub;
    mailcowAcme = ../.keys/mailcow-acme.pub;
    harmonia = ../.keys/harmonia.pub;
  };
  sshHostKeys = {
    mail-vm = ../.keys/mail-vm-host.pub;
  };
  # age recipients that every secret is encrypted to (see `secrets.nix`)
  ageKeyFiles = {
    dev = ../.keys/dev.pub;
    slop-broker = ../.keys/slop-broker.pub;
  };
}
