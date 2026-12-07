{ lib, assignments, allAssignments, ... }:
let
  inherit (lib.my.c.colony.prefixes) vip1 vip2 vip3 all;
  inherit (lib.my.c.as211024.aggregates) v4 v6;
  inherit (lib.my.bgp) upstream routeServer peer;

  coloclue4 = [ "upstream4_coloclue_dc6_1" "upstream4_coloclue_dc6_2" ];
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
      # So we can see routes we announce from other routers
      allowLocalAs = true;
      rpki.validators.local.address = "::1";

      prefixes = {
        "${assignments.internal.ipv4.address}/32".announce = false;
        # Colony VIPs, announced only to ColoClue
        ${vip1}.announceTo = coloclue4;
        ${vip2}.announceTo = coloclue4;
        ${vip3}.announceTo = coloclue4;

        ${v4} = { };

        ${v6.internal} = { };
        ${v6.colony} = { };
        # Not announced from here: we have issues with sending ICMPv6 too big back on the wrong
        # interface right now...
        ${v6.home}.announce = false;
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
        originate = [ all.v4 ];
        # Colony has its own Tailscale node (`waffletail`)
        ignore = [ lib.my.c.tailscale.prefix.v4 lib.my.c.tailscale.prefix.v6 ];
      };
      directInterfaces = [ "wan" "clue-ix" "frys-ix" "nl-ix" "fogixp" "ifog-transit" ];
      kernel = {
        ipv4 = {
          installBgp = true;
          # Our own address, for traffic `estuary` starts itself
          sourceAddress = assignments.mesh.ipv4.address;
        };
        ipv6.installBgp = true;
      };

      sessions = {
        bgptools = lib.my.bgp.bgptools {
          neighbor = "2a0c:2f07:9459::b10";
          sourceAddress = assignments.base.ipv6.address;
        };

        upstream4_coloclue_dc6_1 = upstream 8283 "ColoClue dc6-1" "94.142.240.252" // coloclue;
        upstream4_coloclue_dc6_2 = upstream 8283 "ColoClue dc6-2" "94.142.240.253" // coloclue;
        upstream6_coloclue_dc6_1 = upstream 8283 "ColoClue dc6-1" "2a02:898:0:20::e1" // coloclue;
        upstream6_coloclue_dc6_2 = upstream 8283 "ColoClue dc6-2" "2a02:898:0:20::e2" // coloclue;

        upstream6_ifog = upstream 34927 "iFog transit" "2a0c:9a40:100f:370::1";

        upstream6_frysix_he = frysix (upstream 6939 "Hurricane Electric" "2001:7f8:10f::1b1b:154");

        # Not working so well lately...
        upstream4_fogixp_efero = fogixp (upstream 208431 "efero transit" "185.1.147.107") // { enable = false; };
        upstream6_fogixp_efero = fogixp (upstream 208431 "efero transit" "2001:7f8:ca:1::107") // { enable = false; };

        ixp4_clueix_rs1 = clueix (routeServer 218511 "Route server 1" "185.0.26.253") // {
          localRole = "rs_client";
          ttlSecurity = true;
        };
        ixp6_clueix_rs1 = clueix (routeServer 218511 "Route server 1" "2001:7f8:154::21:8511:1") // {
          localRole = "rs_client";
          ttlSecurity = true;
        };
        ixp4_clueix_rs2 = clueix (routeServer 218511 "Route server 2" "185.0.26.254") // {
          localRole = "rs_client";
          ttlSecurity = true;
        };
        ixp6_clueix_rs2 = clueix (routeServer 218511 "Route server 2" "2001:7f8:154::21:8511:2") // {
          localRole = "rs_client";
          ttlSecurity = true;
        };

        peer4_clueix_luje = clueix (peer 212855 "LUJE.net" "185.0.26.1");
        peer6_clueix_luje = clueix (peer 212855 "LUJE.net" "2001:7f8:154::21:2855:1");

        ixp4_frysix_rs3 = frysix (routeServer 56393 "Route server 3" "185.1.160.255");
        ixp6_frysix_rs3 = frysix (routeServer 56393 "Route server 3" "2001:7f8:10f::dc49:1");
        ixp4_frysix_rs4 = frysix (routeServer 56393 "Route server 4" "185.1.161.0");
        ixp6_frysix_rs4 = frysix (routeServer 56393 "Route server 4" "2001:7f8:10f::dc49:2");

        peer4_frysix_luje = frysix (peer 212855 "LUJE.net" "185.1.160.152");
        peer6_frysix_luje = frysix (peer 212855 "LUJE.net" "2001:7f8:10f::3:3f95:152");

        peer4_frysix_he = frysix (peer 6939 "Hurricane Electric" "185.1.160.154");

        peer4_frysix_cloudflare1 = frysix (peer 13335 "Cloudflare 1" "185.1.160.217");
        peer4_frysix_cloudflare2 = frysix (peer 13335 "Cloudflare 2" "185.1.160.109");
        peer6_frysix_cloudflare1 = frysix (peer 13335 "Cloudflare 1" "2001:7f8:10f::3417:217");
        peer6_frysix_cloudflare2 = frysix (peer 13335 "Cloudflare 2" "2001:7f8:10f::3417:109");

        peer4_frysix_jurrian = frysix (peer 212635 "AS212635 aka jurrian" "185.1.160.134");
        peer6_frysix_jurrian = frysix (peer 212635 "AS212635 aka jurrian" "2001:7f8:10f::3:3e9b:134");

        peer4_frysix_meta1 = frysix (peer 32934 "Meta 1" "185.1.160.225");
        peer4_frysix_meta2 = frysix (peer 32934 "Meta 2" "185.1.160.226");
        peer6_frysix_meta1 = frysix (peer 32934 "Meta 1" "2001:7f8:10f::80a6:225");
        peer6_frysix_meta2 = frysix (peer 32934 "Meta 2" "2001:7f8:10f::80a6:226");

        ixp4_nlix_rs1 = nlix (routeServer 34307 "Route server 1" "193.239.116.255");
        ixp6_nlix_rs1 = nlix (routeServer 34307 "Route server 1" "2001:7f8:13::a503:4307:1");
        ixp4_nlix_rs2 = nlix (routeServer 34307 "Route server 2" "193.239.117.0");
        ixp6_nlix_rs2 = nlix (routeServer 34307 "Route server 2" "2001:7f8:13::a503:4307:2");

        peer4_nlix_luje = nlix (peer 212855 "LUJE.net" "193.239.116.87");
        peer6_nlix_luje = nlix (peer 212855 "LUJE.net" "2001:7f8:13::a521:2855:1");

        peer4_nlix_meta1 = nlix (peer 32934 "Meta 1" "193.239.116.147");
        peer4_nlix_meta2 = nlix (peer 32934 "Meta 2" "193.239.116.148");
        peer6_nlix_meta1 = nlix (peer 32934 "Meta 1" "2001:7f8:13::a503:2934:1");
        peer6_nlix_meta2 = nlix (peer 32934 "Meta 2" "2001:7f8:13::a503:2934:2");

        peer4_nlix_jurrian = nlix (peer 212635 "AS212635 aka jurrian" "193.239.117.55");
        peer6_nlix_jurrian = nlix (peer 212635 "AS212635 aka jurrian" "2001:7f8:13::a521:2635:1");

        peer4_nlix_apple = nlix (peer 714 "Apple" "193.239.117.113");
        peer6_nlix_apple = nlix (peer 714 "Apple" "2001:7f8:13::a500:714:2");

        peer4_nlix_cloudflare1 = nlix (peer 13335 "Cloudflare 1" "193.239.117.14") // { enable = false; };
        peer4_nlix_cloudflare2 = nlix (peer 13335 "Cloudflare 2" "193.239.117.114") // { enable = false; };
        peer4_nlix_cloudflare3 = nlix (peer 13335 "Cloudflare 3" "193.239.118.138") // { enable = false; };
        peer6_nlix_cloudflare1 = nlix (peer 13335 "Cloudflare 1" "2001:7f8:13::a501:3335:1") // { enable = false; };
        peer6_nlix_cloudflare2 = nlix (peer 13335 "Cloudflare 2" "2001:7f8:13::a501:3335:2") // { enable = false; };
        peer6_nlix_cloudflare3 = nlix (peer 13335 "Cloudflare 3" "2001:7f8:13::a501:3335:3") // { enable = false; };

        ixp4_fogixp_rs1 = fogixp (routeServer 47498 "Route server 1" "185.1.147.111");
        ixp6_fogixp_rs1 = fogixp (routeServer 47498 "Route server 1" "2001:7f8:ca:1::111");
        ixp4_fogixp_rs2 = fogixp (routeServer 47498 "Route server 2" "185.1.147.222");
        ixp6_fogixp_rs2 = fogixp (routeServer 47498 "Route server 2" "2001:7f8:ca:1::222");

        peer4_fogixp_jurrian = fogixp (peer 212635 "AS212635 aka jurrian" "185.1.147.34");
        peer6_fogixp_jurrian = fogixp (peer 212635 "AS212635 aka jurrian" "2001:7f8:ca:1::34");

        peer4_fogixp_luje = fogixp (peer 212855 "LUJE.net" "185.1.147.42");
        peer6_fogixp_luje = fogixp (peer 212855 "LUJE.net" "2001:7f8:ca:1::42");
      };
    };
  };
}
