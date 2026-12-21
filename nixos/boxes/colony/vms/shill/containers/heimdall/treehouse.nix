# The `treehouse` looking glass, fed by our routers over BMP (`my.bgp.bmp`) and published by
# `middleman` as `lg.as211024.net`, with traceroute and ping from the routers through their probe
# agents (`my.bgp.bmp.probe`)
{ lib, config, systems, allAssignments, ... }:
let
  inherit (lib)
    attrValues concatMap elem filter genAttrs mapAttrs' nameValuePair optional optionalAttrs unique;
  inherit (lib.my.nft) matchSaddr;
  inherit (lib.my.c.as211024) asn bgpSites;

  bmpPort = 1790;
  httpPort = 29184;

  # The routers that send their sessions' routes
  routers = [ "estuary" "britway" "river" "stream" ];
  bgpOf = router: systems.${router}.configuration.config.my.bgp;

  # Every address a router has, which its BMP session may come from: the home routers' include the
  # mesh VIPs, which either may hold
  routerAssignments = router: attrValues allAssignments.${router}
    ++ optional (elem router lib.my.c.home.routers) lib.my.c.home.vips.mesh;
  addressesOf = router: filter (a: a != null)
    (concatMap (a: [ (a.ipv4.address or a.v4 or null) (a.ipv6.address or a.v6 or null) ]) (routerAssignments router));

  # Ours (see `docs/networking.md#bgp-communities`)
  a = toString asn;
  communityLabels = {
    "${a}:1:1" = "Learned from an upstream";
    "${a}:1:2" = "Learned from an IXP route server";
    "${a}:1:3" = "Learned from a direct peer";
    "${a}:1:4" = "Learned over iBGP from another of our routers";
    "${a}:3:1" = "Outside the neighbour's IRR prefix list";
  } // mapAttrs' (site: n: nameValuePair "${a}:2:${toString n}" "Our prefix, originated at ${site}") bgpSites;
in
{
  my.secrets.files."treehouse/probe-token.txt" = { };

  my.firewall.extraRules = ''
    table inet filter {
      chain input {
        ${matchSaddr (unique (concatMap routerAssignments routers)) "tcp dport ${toString bmpPort} accept"}
        ${matchSaddr allAssignments.middleman.internal "tcp dport ${toString httpPort} accept"}
      }
    }
  '';

  services.treehouse = {
    enable = true;
    # Past it, `treehouse` restarts and the routers send their tables again
    memoryMax = "4G";
    probe.tokenFile = config.age.secrets."treehouse/probe-token.txt".path;

    # RIPE's AS names and NLNOG's lists of other networks' communities, downloaded every day
    lists = {
      asNames.enable = true;
      nlnog.enable = true;
      # The sessions' prefix lists, fetched as the routers fetch theirs
      irr.enable = true;
    };

    settings = {
      bmp.listen = [ "[::]:${toString bmpPort}" ];
      http = {
        listen = [ "[::]:${toString httpPort}" ];
        # From `middleman`, for the probes' limits per client
        client_ip_header = "X-Real-IP";
      };
      web.title = "AS${a} looking glass";

      communities.labels = communityLabels;
      # estuary's Routinator, which the routers validate against
      rpki.rtr = "[${allAssignments.estuary.base.ipv6.address}]:3323";

      routers = genAttrs routers (router: {
        sys_name = (bgpOf router).bmp.systemName;
        addresses = addressesOf router;
        # A list rather than a table keeps BIRD's order
        inherit ((bgpOf router).bmp) sessions;
      } // optionalAttrs (bgpOf router).bmp.probe.enable {
        probe = let p = (bgpOf router).bmp.probe; in "http://[${p.address}]:${toString p.port}";
      });
    };
  };
}
