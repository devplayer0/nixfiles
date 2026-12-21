# Options for `my.bgp`
{ lib, pkgs, config, ... }:
let
  inherit (lib) attrNames genAttrs literalMD mkOption;
  inherit (lib.my) mkOpt' mkBoolOpt' nullOrOpt';
  inherit (import ./util.nix { inherit lib; }) families familyOf roles externalRoles;

  cfg = config.my.bgp;

  prefixOpts = with lib.types; {
    options = {
      announce = mkBoolOpt' true "Whether to announce this prefix to external sessions.";
      announceTo = nullOrOpt' (listOf str) ''
        Networks to announce this prefix to (matching sessions' `network`), rather than every
        external session.
      '';
      ibgp = mkBoolOpt' false ''
        Whether to announce this prefix to our other routers over iBGP. It needs a route in
        `statics`.
      '';
    };
  };

  staticOpts = with lib.types; {
    options = {
      interface = nullOrOpt' str "Interface to route the prefix through.";
      gateway = nullOrOpt' str "Next hop to route the prefix via.";
      unreachable = mkBoolOpt' false ''
        Whether the route is unreachable, so traffic to addresses without a more specific route is
        dropped.
      '';
      install = mkBoolOpt' false "Whether to install the route into the kernel's routing table.";
    };
  };

  # A session option defaulting to the neighbor's PeeringDB entry, for roles that use it
  fromPeeringdb = session: type: get: description: mkOption {
    inherit type description;
    default = if roles.${session.role} ? peeringdb then get (networkOf session.asn) else null;
    defaultText = literalMD "the network's value in `my.bgp.peeringdb`, for peers and route servers";
  };

  sessionOpts = with lib.types; { name, config, ... }: {
    options = {
      enable = mkBoolOpt' true "Whether to enable this session.";
      label = mkOpt' str name ''
        Who the session is with, e.g. `LUJE.net`. The BIRD description adds the IXP and, for a
        single-family session, the address family.
      '';
      ixp = nullOrOpt' str "IXP the session runs over, if any.";
      network = mkOption {
        type = str;
        default = if config.role == "routeServer" && config.ixp != null then "${config.ixp} route servers"
          else lib.removeSuffix " " (lib.head (builtins.match "(.*[^0-9])[0-9]*" config.label));
        defaultText = literalMD "the `label` without a trailing number, or `<ixp> route servers`";
        description = "Name of the neighbor's network, for our routing policy in the RIPE Database.";
      };
      publicAsn = nullOrOpt' ints.unsigned ''
        The neighbor's public ASN, for registry objects, when the session uses a private one.
      '';
      role = mkOpt' (enum (attrNames externalRoles)) "peer" ''
        What the session is for. Sets the default import and export policy and local preference.
      '';
      asn = mkOpt' ints.unsigned null "Neighbor's AS number.";
      neighbor = mkOpt' str null "Neighbor's address.";
      families = mkOption {
        type = listOf (enum families);
        default = [ (familyOf config.neighbor) ];
        defaultText = literalMD "the neighbor address's family";
        description = "Address families the session carries.";
      };
      localAddress = nullOrOpt' str "Local address for the session.";
      sourceAddress = nullOrOpt' str "Source address for the session's TCP connection.";
      multihop = mkOpt' (nullOr (either bool ints.positive)) null ''
        `true` for a multihop session with the default TTL, a number to set the TTL, or `null`
        for a directly connected neighbor.
      '';
      ttlSecurity = mkBoolOpt' false "Whether to use GTSM (RFC 5082).";
      localRole = nullOrOpt' (enum [ "provider" "rs_server" "rs_client" "customer" "peer" ])
        "BGP role (RFC 9234) we take on this session.";
      passwordFile = nullOrOpt' path ''
        File holding the MD5 password as a quoted BIRD string (e.g. `"secret"`).
      '';
      preference = nullOrOpt' ints.unsigned "Local preference, overriding the role's default.";
      maxPrefix = genAttrs families (family: fromPeeringdb config (nullOr ints.positive)
        (n: withHeadroom (n.max_prefix.${family} or null)) ''
        Maximum number of ${family} routes to accept. For peers and route servers, defaults to the
        network's PeeringDB value plus a fifth; upstreams get the role's full-table limit.
      '');
      asSet = fromPeeringdb config (nullOr str) (n: n.as_set or null) ''
        The neighbor's IRR AS-set, possibly prefixed with its registry (e.g. `RIPE::AS-FOO`).
        For peers and route servers, defaults to the network's PeeringDB value.
      '';
      irr = mkOption {
        type = enum [ "enforce" "tag" "off" ];
        default = if config.role == "peer" && config.asSet != null then "enforce" else "off";
        defaultText = literalMD "`enforce` for peers with an `asSet`, otherwise `off`";
        description = ''
          How to use the prefix list built from the neighbor's `asSet`: reject routes outside it,
          tag them with `(asn, 3, 1)` and accept them, or ignore it.
        '';
      };
      limitAction = nullOrOpt' (enum [ "warn" "block" "restart" "disable" ])
        "What to do when the session goes over `maxPrefix`, overriding the role's default.";
      stripAsns = mkOpt' (listOf ints.unsigned) [ ] ''
        ASNs to remove from paths learned on this session before they're checked, for a neighbor
        that puts private ASNs of its own into every path.
      '';
      neighborSpace = mkOpt' (listOf str) [ ] ''
        The neighbor's own address space (CIDRs). Routes within it are accepted at any prefix
        length and with private ASNs in the path, for a network's internal routes to its members.
        Bogon, own-prefix and RPKI checks still apply.
      '';
      extraConfig = mkOpt' lines "" "Extra BIRD config for the protocol.";
    };
  };

  networkOf = asn: cfg.peeringdb.${toString asn} or { };
  # PeeringDB max-prefix values are often close to what a network actually sends
  withHeadroom = n: if n == null then null else n + n / 5;
in
{
  options.my.bgp = with lib.types; {
    enable = mkBoolOpt' false "Whether to run BIRD as a BGP router.";
    package = mkOpt' package pkgs.bird3 "BIRD package to run.";
    asn = mkOpt' ints.unsigned lib.my.c.as211024.asn "Our AS number.";
    routerId = nullOrOpt' str "Router ID, an IPv4 address. Set this or `routerIdFrom`.";
    routerIdFrom = nullOrOpt' str "Interface whose address is used as the router ID.";
    site = nullOrOpt' ints.unsigned ''
      Site number (from `lib.my.c.as211024.bgpSites`) for the `(asn, 2, site)` community marking
      prefixes originated here. When set, only prefixes carrying an origin community (from any
      site, as routes learned over iBGP keep theirs) are announced externally.
    '';
    allowLocalAs = mkBoolOpt' false ''
      Whether to keep routes with our own AS in the path from external sessions, rather than
      BIRD dropping them on arrival. The import filters still reject them, so they're only kept as
      filtered: they show how others route to our prefixes, in `show route filtered` and over BMP.
    '';

    prefixes = mkOpt' (attrsOf (submodule prefixOpts)) { } ''
      Our own prefixes, by CIDR, and where they're announced. They (and anything within them) are
      never accepted from outside. Ones with `announce` go out to external sessions, exactly as
      listed, when there's a route for them; ones with only `ibgp` are internal, announced to our
      other routers but nowhere else.
    '';
    statics = mkOpt' (attrsOf (submodule staticOpts)) { } "Static routes, by CIDR.";

    ibgp = {
      enable = mkBoolOpt' false "Whether to run iBGP with our other routers.";
      peers = mkOption {
        type = attrsOf (submodule {
          options = {
            neighbor = genAttrs families (family: nullOrOpt' str
              "Peer's ${family} address, for a session carrying ${family} routes.");
            interface = mkOpt' str null "Interface the peer is directly connected on.";
          };
        });
        default = { };
        description = ''
          Routers to run iBGP with, by name: one session per family each. `lib.my.bgp.meshIbgp`
          gives the settings for our L2 mesh.
        '';
      };
      localAddress = genAttrs families (family: nullOrOpt' str "Our ${family} address for iBGP sessions.");
      accept = genAttrs families (family: mkOpt' (listOf str) [ ] ''
        Prefixes ${family} routes from iBGP must fall within; anything else is rejected.
      '');
      nextHop = genAttrs families (family: nullOrOpt' str ''
        Next hop to announce over iBGP for ${family} routes, rather than our own address.
      '');
      ignore = mkOpt' (listOf str) [ ] ''
        Prefixes (and anything within them) to reject from iBGP, for ones this router reaches
        some other way.
      '';
      holdTime = nullOrOpt' ints.positive ''
        Seconds without a message before a session is declared down (keepalives go at a third of
        it), rather than BIRD's default of 240.
      '';
      bfd = {
        enable = mkBoolOpt' false ''
          Whether to use BFD (single hop) to tell much sooner when a peer is unreachable. Peers
          without it keep their sessions, just without BFD.
        '';
        interval = mkOpt' ints.positive 300 "Milliseconds between BFD packets, each way.";
        multiplier = mkOpt' ints.positive 5 "Packets missed in a row before a peer is down.";
      };
    };
    directInterfaces = mkOpt' (listOf str) [ ] "Interfaces to import connected routes from.";

    kernel = genAttrs families (family: {
      install = {
        external = mkBoolOpt' false ''
          Whether to install ${family} routes learned from external sessions into the kernel's
          routing table. Static routes are installed by their own `install`.
        '';
        ibgp = mkBoolOpt' true ''
          Whether to install ${family} routes learned over iBGP into the kernel's routing table.
        '';
      };
      sourceAddress = nullOrOpt' str "Source address (`krt_prefsrc`) for routes from external sessions.";
    });

    rpki.validators = mkOpt' (attrsOf (submodule {
      options = {
        address = mkOpt' str null "Validator's RTR address.";
        port = mkOpt' port 3323 "Validator's RTR port.";
      };
    })) { } ''
      RTR servers for route origin validation. When any are set, routes that fail validation are
      rejected on import.
    '';

    rpsl = mkOption {
      type = attrs;
      readOnly = true;
      internal = true;
      description = ''
        Routing policy for our RIPE `aut-num`, by neighbor ASN, generated from the sessions (see
        `ripe-aut-num`).
      '';
    };
    peeringdb = mkOpt' (attrsOf attrs) lib.my.bgp.peeringdb ''
      Network details from PeeringDB, by ASN, with `as_set` and `max_prefix.{ipv4,ipv6}` used as
      session defaults.
    '';
    sessions = mkOpt' (attrsOf (submodule sessionOpts)) { } "BGP sessions, by BIRD protocol name.";
    neighbors = mkOpt' (attrsOf (submodule {
      freeformType = attrsOf anything;
      options.addresses = mkOpt' (listOf str) [ ] "The neighbor's addresses, a session each.";
    })) { } ''
      Neighbors to run a session with at each of their `addresses`, by name. Each becomes a session
      in `sessions` named `<kind><4|6>_<name>`, where the kind is `upstream`, `ixp` (for route
      servers) or `peer`. The other attributes are the sessions' options.
    '';
    extraConfig = mkOpt' lines "" "Extra BIRD config.";

    bmp = {
      enable = mkBoolOpt' false ''
        Whether to send the routes BIRD's sessions receive, as received and as accepted, to a BMP
        station such as the `treehouse` looking glass. Routes as received need import tables,
        which sessions have when RPKI is on. BIRD needs a patch for a full table to arrive, so
        `package` defaults to `treehouse`'s `bird-bmp` (BIRD 3); `bird2-bmp` is BIRD 2's.
      '';
      station = {
        address = mkOpt' str null "The station's IP address.";
        port = mkOpt' port 1790 "The station's port.";
      };
      systemName = mkOpt' str config.networking.hostName ''
        The name BIRD gives the station, which identifies the router to it.
      '';
      txBufferLimit = mkOpt' ints.positive 64 "MB of backlog before BIRD gives up on the station.";
      probe = {
        enable = mkBoolOpt' false ''
          Whether to run `treehouse`'s probe agent (`services.treehouse-probe`), which runs
          traceroute and ping from the router for the station, with the token in the
          `treehouse/probe-token.txt` secret. Only the station may reach it.
        '';
        address = mkOpt' str null "The IPv6 address the agent listens on, which the station reaches.";
        port = mkOpt' port 29185 "The agent's port.";
      };
      sessions = mkOption {
        type = listOf attrs;
        readOnly = true;
        description = ''
          The BGP sessions, in the order BIRD's configuration has them, as `treehouse`'s
          configuration lists a router's sessions (`name`, `neighbor`, `asn`, `description`, and
          `as_set` for those whose routes are checked against IRR).
        '';
      };
    };
  };
}
