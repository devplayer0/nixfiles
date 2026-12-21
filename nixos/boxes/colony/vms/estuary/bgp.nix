{ lib, assignments, allAssignments, ... }:
let
  inherit (lib.my.c.colony.prefixes) vip1 vip2 vip3 all;
  inherit (lib.my.c.as211024.aggregates) v4 v6;
  inherit (lib.my.bgp) upstream routeServer peer;

  # ColoClue's routes to its members (long prefixes, members' private ASNs), within its registered
  # space (`bgpq4 AS8283`)
  coloclue = {
    network = "ColoClue";
    neighborSpace = [
      "94.142.240.0/21"
      "185.52.224.0/22"
      "91.208.34.0/24"
      "203.56.44.0/24"
      "2001:678:688::/48"
      "2a02:898::/32"
    ];
  };

  ixp = name: s: s // { ixp = name; };
  clueix = ixp "Clue-IX";
  frysix = ixp "Frys-IX";
  fogixp = ixp "FogIXP";
  clueixRs = { localRole = "rs_client"; ttlSecurity = true; };
  # NL-ix sessions sit just below the same kind of session elsewhere
  nlix = s: ixp "NL-ix" s // { preference = (if s.role == "peer" then 120 else 110) - 1; };
in
{
  config = {
    # Count what leaves through the static default rather than a BGP route: the gateway address
    # differs from every BGP next hop. `nft list counters table inet default-route` shows them.
    my.firewall.extraRules = ''
      table inet default-route {
        counter ipv4 {}
        counter ipv6 {}
        chain postrouting {
          type filter hook postrouting priority filter;
          oifname wan rt ip nexthop ${assignments.internal.ipv4.gateway} counter name ipv4
          oifname wan rt ip6 nexthop ${assignments.internal.ipv6.gateway} counter name ipv6
        }
      }
    '';

    my.bgp = {
      enable = true;
      routerIdFrom = "wan";
      site = lib.my.c.as211024.bgpSites.colony;
      # Shows others' routes to our prefixes, as filtered
      allowLocalAs = true;
      rpki.validators.local.address = "::1";

      # To the looking glass
      bmp = {
        enable = true;
        station.address = allAssignments.heimdall.internal.ipv6.address;
        # Traceroute and ping from here, over the mesh
        probe = {
          enable = true;
          address = assignments.mesh.ipv6.address;
        };
      };

      prefixes = {
        "${assignments.internal.ipv4.address}/32".announce = false;
        # Colony VIPs, announced only to ColoClue
        ${vip1}.announceTo = [ "ColoClue" ];
        ${vip2}.announceTo = [ "ColoClue" ];
        ${vip3}.announceTo = [ "ColoClue" ];

        ${v4} = { };

        ${v6.internal} = { };
        # Also to our other routers, so they reach colony over the mesh
        ${v6.colony}.ibgp = true;
        # Not announced from here: we have issues with sending ICMPv6 too big back on the wrong
        # interface right now...
        ${v6.home}.announce = false;

        # Internal, for our other routers
        ${all.v4} = { announce = false; ibgp = true; };
      };
      statics = lib.my.bgp.meshStatics // {
        # Drop traffic to addresses in the block that aren't routed anywhere
        ${v4} = { unreachable = true; install = true; };

        ${vip1} = { interface = "base"; install = true; };
        ${vip2} = { interface = "base"; install = true; };
        ${vip3} = { interface = "base"; install = true; };
        ${v6.colony}.interface = "base";

        # For iBGP: the routes within it are more specific
        ${all.v4}.unreachable = true;
      };
      ibgp = lib.my.bgp.meshIbgp { name = "estuary"; inherit allAssignments; } // {
        enable = true;
        # Colony has its own Tailscale node (`waffletail`)
        ignore = [ lib.my.c.tailscale.prefix.v4 lib.my.c.tailscale.prefix.v6 ];
      };
      directInterfaces = [ "wan" "clue-ix" "frys-ix" "nl-ix" "fogixp" "ifog-transit" ];
      kernel = {
        ipv4 = {
          install.external = true;
          # Our own address, for traffic `estuary` starts itself
          sourceAddress = assignments.mesh.ipv4.address;
        };
        ipv6.install.external = true;
      };

      neighbors = {
        coloclue_dc6_1 = upstream 8283 "ColoClue dc6-1" [ "94.142.240.252" "2a02:898:0:20::e1" ] // coloclue;
        coloclue_dc6_2 = upstream 8283 "ColoClue dc6-2" [ "94.142.240.253" "2a02:898:0:20::e2" ] // coloclue;

        # Not working so well lately...
        fogixp_efero = fogixp (upstream 208431 "efero transit" [ "185.1.147.107" "2001:7f8:ca:1::107" ])
          // { enable = false; };

        clueix_rs1 = clueix (routeServer 218511 "Route server 1" [ "185.0.26.253" "2001:7f8:154::21:8511:1" ])
          // clueixRs;
        clueix_rs2 = clueix (routeServer 218511 "Route server 2" [ "185.0.26.254" "2001:7f8:154::21:8511:2" ])
          // clueixRs;

        clueix_luje = clueix (peer 212855 "LUJE.net" [ "185.0.26.1" "2001:7f8:154::21:2855:1" ]);

        frysix_rs3 = frysix (routeServer 56393 "Route server 3" [ "185.1.160.255" "2001:7f8:10f::dc49:1" ]);
        frysix_rs4 = frysix (routeServer 56393 "Route server 4" [ "185.1.161.0" "2001:7f8:10f::dc49:2" ]);

        frysix_luje = frysix (peer 212855 "LUJE.net" [ "185.1.160.152" "2001:7f8:10f::3:3f95:152" ]);

        frysix_cloudflare1 = frysix (peer 13335 "Cloudflare 1" [ "185.1.160.217" "2001:7f8:10f::3417:217" ]);
        frysix_cloudflare2 = frysix (peer 13335 "Cloudflare 2" [ "185.1.160.109" "2001:7f8:10f::3417:109" ]);

        frysix_jurrian = frysix (peer 212635 "AS212635 aka jurrian" [ "185.1.160.134" "2001:7f8:10f::3:3e9b:134" ]);

        frysix_meta1 = frysix (peer 32934 "Meta 1" [ "185.1.160.225" "2001:7f8:10f::80a6:225" ]);
        frysix_meta2 = frysix (peer 32934 "Meta 2" [ "185.1.160.226" "2001:7f8:10f::80a6:226" ]);

        nlix_rs1 = nlix (routeServer 34307 "Route server 1" [ "193.239.116.255" "2001:7f8:13::a503:4307:1" ]);
        nlix_rs2 = nlix (routeServer 34307 "Route server 2" [ "193.239.117.0" "2001:7f8:13::a503:4307:2" ]);

        nlix_luje = nlix (peer 212855 "LUJE.net" [ "193.239.116.87" "2001:7f8:13::a521:2855:1" ]);

        nlix_meta1 = nlix (peer 32934 "Meta 1" [ "193.239.116.147" "2001:7f8:13::a503:2934:1" ]);
        nlix_meta2 = nlix (peer 32934 "Meta 2" [ "193.239.116.148" "2001:7f8:13::a503:2934:2" ]);

        nlix_jurrian = nlix (peer 212635 "AS212635 aka jurrian" [ "193.239.117.55" "2001:7f8:13::a521:2635:1" ]);

        nlix_apple = nlix (peer 714 "Apple" [ "193.239.117.113" "2001:7f8:13::a500:714:2" ]);

        nlix_cloudflare1 = nlix (peer 13335 "Cloudflare 1" [ "193.239.117.14" "2001:7f8:13::a501:3335:1" ])
          // { enable = false; };
        nlix_cloudflare2 = nlix (peer 13335 "Cloudflare 2" [ "193.239.117.114" "2001:7f8:13::a501:3335:2" ])
          // { enable = false; };
        nlix_cloudflare3 = nlix (peer 13335 "Cloudflare 3" [ "193.239.118.138" "2001:7f8:13::a501:3335:3" ])
          // { enable = false; };

        fogixp_rs1 = fogixp (routeServer 47498 "Route server 1" [ "185.1.147.111" "2001:7f8:ca:1::111" ]);
        fogixp_rs2 = fogixp (routeServer 47498 "Route server 2" [ "185.1.147.222" "2001:7f8:ca:1::222" ]);

        fogixp_jurrian = fogixp (peer 212635 "AS212635 aka jurrian" [ "185.1.147.34" "2001:7f8:ca:1::34" ]);

        fogixp_luje = fogixp (peer 212855 "LUJE.net" [ "185.1.147.42" "2001:7f8:ca:1::42" ]);
      };

      # Sessions that don't pair up by name
      sessions = {
        bgptools = lib.my.bgp.bgptools {
          neighbor = "2a0c:2f07:9459::b10";
          sourceAddress = assignments.base.ipv6.address;
        };

        upstream6_ifog = upstream 34927 "iFog transit" "2a0c:9a40:100f:370::1";

        # Hurricane Electric is both an upstream (IPv6) and a peer (IPv4) on Frys-IX
        upstream6_frysix_he = frysix (upstream 6939 "Hurricane Electric" "2001:7f8:10f::1b1b:154");
        peer4_frysix_he = frysix (peer 6939 "Hurricane Electric" "185.1.160.154");
      };
    };
  };
}
