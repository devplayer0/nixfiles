# The network inventory: every network and every host with a fixed address or a name, evaluated
# outside any NixOS config. See `docs/networking.md#network-inventory`.
{ lib, config, ... }:
let
  inherit (builtins) attrValues elem isInt mapAttrs;
  inherit (lib) concatMap flatten unique optional optionals filter mapAttrsToList mkOption types;
  inherit (lib.my) mkOpt' mkBoolOpt' duplicates net;

  cfg = config.nixos.inventory;

  # An address in `prefix` from a host index or suffix
  inPrefix = prefix: a: if a == null || prefix == null then null else net.cidr.host a prefix;

  routedOpts = with types; {
    options = {
      prefix = mkOpt' net.types.cidr null "Prefix routed to the host.";
      via = mkOpt' str null "Network (one of the host's own, in `onLink`) whose address the prefix is routed to.";
    };
  };

  addressOpts = { hostName, host }: with types; { name, config, ... }:
  let
    network = cfg.networks.${name} or (throw "Host `${hostName}` is on unknown network `${name}`");
    gw = network.gateway;

    # A host is never its own gateway, nor that of a VIP it owns
    ownGateway = gw.host != null && (gw.host == hostName || elem hostName cfg.hosts.${gw.host}.owners);
    # An address that supplies the host's canonical A or AAAA record leaves its PTR record to it
    ptrToCanonical = fam: host.dns.${fam} == name && config.name != host.dns.name;

    prefixLength = p: if p == null then null else net.cidr.length p;
  in
  {
    options = {
      v4 = mkOpt' (nullOr (either ints.unsigned net.types.ipv4)) null
        "IPv4 address: a host index into the network's prefix, or a full address a provider assigned.";
      v6 = mkOpt' (nullOr str) null "IPv6 address: a suffix in the network's prefix, such as `::3:1`.";
      slaac = mkBoolOpt' false "Whether `v6` is a SLAAC token, rather than a static address.";

      name = mkOpt' str host.dns.name "DNS name for this address.";
      altNames = mkOpt' (listOf str) [ ] "Extra DNS names for this address.";
      domain = mkOpt' (nullOr str) network.domain "DNS domain for this address.";
      visible = mkBoolOpt' true "Whether DNS includes this address.";
      genPTR = {
        v4 = mkBoolOpt' (!(ptrToCanonical "a")) "Whether to generate a PTR record for the IPv4 address.";
        v6 = mkBoolOpt' (!(ptrToCanonical "aaaa")) "Whether to generate a PTR record for the IPv6 address.";
      };

      mtu = mkOpt' (nullOr ints.unsigned) network.mtu "Interface MTU.";
      mask = {
        v4 = mkOpt' (nullOr ints.u8) (prefixLength network.prefix.v4) "IPv4 prefix length.";
        v6 = mkOpt' (nullOr ints.u8) (prefixLength network.prefix.v6) "IPv6 prefix length.";
      };
      gateway = {
        v4 = mkOpt' (nullOr str) (if ownGateway then null else gw.v4) "IPv4 gateway.";
        v6 = mkOpt' (nullOr str) (if ownGateway then null else gw.v6) "IPv6 gateway.";
      };

      address = {
        v4 = mkOption {
          type = nullOr str;
          readOnly = true;
          description = "Resolved IPv4 address.";
        };
        v6 = mkOption {
          type = nullOr str;
          readOnly = true;
          description = "Resolved IPv6 address.";
        };
      };
    };

    config.address = {
      # A full IPv4 address is kept as it is
      v4 = if isInt config.v4 then inPrefix network.prefix.v4 config.v4 else config.v4;
      v6 = inPrefix network.prefix.v6 config.v6;
    };
  };

  hostOpts = with types; { name, config, ... }@args: {
    options = {
      kind = mkOpt' (enum [ "box" "vm" "container" "vip" "device" ]) "box" ''
        What the host is: a box, a VM or container (with a `parent`), a VIP (with `owners`) or
        another device.
      '';
      parent = mkOpt' (nullOr str) null "Host this VM or container runs on.";
      owners = mkOpt' (listOf str) [ ] "Hosts this VIP floats between.";
      mac = mkOpt' (nullOr net.types.mac) null "MAC address, for DHCP reservations.";

      onLink = mkOpt' (attrsOf (submodule (addressOpts { hostName = name; host = args.config; }))) { }
        "On-link addresses, by network.";
      routed = mkOpt' (attrsOf (submodule routedOpts)) { } "Prefixes routed to the host, by name.";

      dns = {
        name = mkOpt' str name "Canonical DNS name.";
        a = mkOpt' (nullOr str) null ''
          Network (in `onLink`) or routed prefix (in `routed`) whose IPv4 address the canonical name
          resolves to, when that address has another name.
        '';
        aaaa = mkOpt' (nullOr str) null ''
          Network (in `onLink`) or routed prefix (in `routed`) whose IPv6 address the canonical name
          resolves to, when that address has another name.
        '';
      };
    };
  };

  networkOpts = with types; { name, config, ... }:
  let
    gwHost =
      if config.gateway.host == null then null
      else cfg.hosts.${config.gateway.host}.onLink.${name}.address or null;
  in
  {
    options = {
      kind = mkOpt' (enum [ "lan" "uplink" "mesh" "vpn" ]) "lan" ''
        What the network is: a LAN, a provider's network that a box is a customer on, the AS211024
        mesh or a VPN.
      '';
      site = mkOpt' (nullOr str) null "Site the network is at (null for networks spanning sites).";
      prefix = {
        v4 = mkOpt' (nullOr net.types.cidrv4) null "IPv4 prefix.";
        v6 = mkOpt' (nullOr net.types.cidrv6) null "IPv6 prefix.";
      };
      domain = mkOpt' (nullOr str) null "DNS domain for addresses on the network.";
      mtu = mkOpt' (nullOr ints.unsigned) null "MTU.";
      vlan = mkOpt' (nullOr ints.u16) null "802.1Q VLAN ID.";
      gateway = {
        host = mkOpt' (nullOr str) null "Host (usually a VIP) whose addresses on the network are its gateway.";
        v4 = mkOpt' (nullOr net.types.ipv4) (gwHost.v4 or null)
          "IPv4 gateway. Defaults to `host`'s address; set it for a gateway outside the inventory.";
        v6 = mkOpt' (nullOr net.types.ipv6) (gwHost.v6 or null)
          "IPv6 gateway. Defaults to `host`'s address; set it for a gateway outside the inventory.";
      };
    };
  };

  # `nixos.allAssignments`-style assignments for a host, for consumers not yet moved to the
  # inventory. A routed prefix becomes an assignment that carries the canonical name, with the
  # AAAA record's address.
  toAssignments = hostName: host:
  let
    onLink = mapAttrs (_: a: {
      inherit (a) name altNames visible domain mtu;
      ipv4 = {
        address = if a.address.v4 != null then a.address.v4
          else throw "`${hostName}` has no IPv4 address, which `allAssignments` requires";
        mask = a.mask.v4;
        gateway = a.gateway.v4;
        genPTR = a.genPTR.v4;
      };
      ipv6 = {
        address = a.address.v6;
        mask = a.mask.v6;
        iid = if a.slaac then a.v6 else null;
        gateway = a.gateway.v6;
        genPTR = a.genPTR.v6;
      };
    }) host.onLink;

    routed = mapAttrs (key: r:
      let
        aaaa = if host.dns.aaaa == null then null else host.onLink.${host.dns.aaaa} or null;
      in
      if host.dns.a != key
      then throw "`allAssignments` can't represent `${hostName}`'s routed prefix `${key}`"
      else {
        inherit (host.dns) name;
        altNames = [ ];
        visible = true;
        inherit (host.onLink.${r.via}) domain;
        mtu = null;
        ipv4 = {
          address = net.cidr.host 0 r.prefix;
          mask = net.cidr.length r.prefix;
          gateway = null;
          genPTR = true;
        };
        ipv6 = {
          address = aaaa.address.v6 or null;
          mask = aaaa.mask.v6 or 64;
          iid = null;
          gateway = null;
          genPTR = true;
        };
      }) host.routed;
  in
  onLink // routed;
in
{
  imports = [
    ./mesh.nix
    ./home.nix
    ./britway.nix
    ./britnet.nix
  ];

  options.nixos.inventory = with types; {
    networks = mkOpt' (attrsOf (submodule networkOpts)) { } "Networks, by name.";
    hosts = mkOpt' (attrsOf (submodule hostOpts)) { } "Hosts with a fixed address or a name, by name.";
    assignments = mkOption {
      type = raw;
      readOnly = true;
      internal = true;
      description = "The hosts' addresses as `nixos.allAssignments`-style assignments.";
    };
  };

  config = {
    assertions =
    let
      hosts = attrValues (mapAttrs (name: host: host // { inherit name; }) cfg.hosts);

      # A host may repeat its own address or name, but no other host may use it
      routedAddress = r: if net.cidr.size r.prefix == 0 then net.cidr.host 0 r.prefix else r.prefix;
      addressesOf = host: unique (filter (a: a != null) (
        concatMap (a: [ a.address.v4 a.address.v6 ]) (attrValues host.onLink) ++
        map routedAddress (attrValues host.routed)));
      dupAddresses = duplicates (concatMap addressesOf hosts);

      fqdn = name: domain: "${name}.${domain}";
      canonicalDomain = host:
        let src = if host.dns.a != null then host.dns.a else host.dns.aaaa; in
        if src == null then null
        else if host.onLink ? ${src} then host.onLink.${src}.domain
        else if host.routed ? ${src} then host.onLink.${host.routed.${src}.via}.domain or null
        else null;
      namesOf = host: unique (
        concatMap
          (a: optionals (a.visible && a.domain != null) (map (n: fqdn n a.domain) ([ a.name ] ++ a.altNames)))
          (attrValues host.onLink) ++
        optional (canonicalDomain host != null) (fqdn host.dns.name (canonicalDomain host)));
      dupNames = duplicates (concatMap namesOf hosts);

      refChecks = host: flatten [
        (mapAttrsToList (key: r: {
          assertion = host.onLink ? ${r.via};
          message = "Host `${host.name}`'s routed prefix `${key}` is via `${r.via}`, which it isn't on";
        }) host.routed)
        (map (fam: let src = host.dns.${fam}; in {
          assertion = src == null || host.onLink ? ${src} || host.routed ? ${src};
          message = "Host `${host.name}`'s `dns.${fam}` names neither one of its networks nor a routed prefix";
        }) [ "a" "aaaa" ])
        (mapAttrsToList (network: a: [
          {
            assertion = a.v4 == null || isInt a.v4 || net.cidr.contains a.v4 cfg.networks.${network}.prefix.v4;
            message = "Host `${host.name}`'s address ${a.address.v4} isn't in network `${network}`";
          }
          {
            assertion = a.slaac -> a.v6 != null;
            message = "Host `${host.name}` has a SLAAC token on `${network}` without `v6`";
          }
        ]) host.onLink)
        (map (o: {
          assertion = cfg.hosts ? ${o};
          message = "Host `${host.name}` has unknown owner `${o}`";
        }) host.owners)
      ];
      gatewayChecks = mapAttrsToList (name: n: {
        assertion = n.gateway.host == null || (cfg.hosts.${n.gateway.host}.onLink or { }) ? ${name};
        message = "Network `${name}`'s gateway `${toString n.gateway.host}` isn't a host on it";
      }) cfg.networks;
    in
    [
      {
        assertion = dupAddresses == [ ];
        message = "Duplicate addresses in the network inventory: ${toString dupAddresses}";
      }
      {
        assertion = dupNames == [ ];
        message = "Duplicate DNS names in the network inventory: ${toString dupNames}";
      }
    ] ++ concatMap refChecks hosts ++ gatewayChecks;

    nixos.inventory.assignments = mapAttrs toAssignments cfg.hosts;
  };
}
