# The network inventory: every network and every host with a fixed address or a name, evaluated
# outside any NixOS config. See `docs/networking.md#network-inventory`.
{ lib, config, ... }:
let
  inherit (builtins) any attrValues elem head isInt length mapAttrs;
  inherit (lib)
    concatMap flatten unique optional optionals filter filterAttrs hasInfix hasPrefix mapAttrs' mapAttrsToList
    mkOption nameValuePair types;
  inherit (lib.my) mkOpt' mkBoolOpt' duplicates net;

  cfg = config.nixos.inventory;

  # An address in `prefix` from a host index or suffix
  inPrefix = prefix: a: if a == null || prefix == null then null else net.cidr.host a prefix;

  # Whether a routed prefix's assignment has the address's IPv6 configuration (see `old.ownsV6`)
  v6Taken = host: key: host.dns.aaaa == key && any (r: r.old.ownsV6) (attrValues host.routed);

  routedOpts = with types; { name, ... }: {
    options = {
      prefix = mkOpt' net.types.cidr null "Prefix routed to the host.";
      via = mkOpt' str null "Address (one of the host's own, in `onLink`) the prefix is routed to.";
      genPTR = mkBoolOpt' true "Whether to generate a PTR record for the prefix's address.";

      # TODO: Remove along with `allAssignments`
      old = {
        key = mkOpt' str name "Name of the prefix's assignment.";
        ownsV6 = mkBoolOpt' false ''
          Whether the prefix's assignment has the IPv6 configuration of the `dns.aaaa` address, whose
          own assignment then has only IPv4. Otherwise it repeats the address.
        '';
      };
    };
  };

  addressOpts = { hostName, host }: with types; { name, config, ... }:
  let
    network = cfg.networks.${config.network}
      or (throw "Host `${hostName}` is on unknown network `${config.network}`");
    gw = network.gateway;

    # A host is never its own gateway, nor that of a VIP it owns
    ownGateway = gw.host != null && (gw.host == hostName || elem hostName cfg.hosts.${gw.host}.owners);
    # An address should have only one PTR record. It's for this address's own name, unless the host's
    # canonical name is a different one that resolves here too (`dns.a` and `dns.aaaa` are keys in
    # `onLink`, like `key`). `castle` and `hi.castle` share an IPv6 address, so `castle` gets its PTR.
    key = name;
    ownPTR = fam: config.name == host.dns.name || host.dns.${fam} != key;

    prefixLength = p: if p == null then null else net.cidr.length p;

    siteCode =
      if host.site == null then throw "Host `${hostName}` needs a `site` for its name on `${config.network}`"
      else cfg.sites.${host.site}.code;
  in
  {
    options = {
      network = mkOpt' str name "Network the address is on, for hosts with several addresses on one network.";
      v4 = mkOpt' (nullOr (either ints.unsigned net.types.ipv4)) null
        "IPv4 address: a host index into the network's prefix, or a full address a provider assigned.";
      v6 = mkOpt' (nullOr str) null "IPv6 address: a suffix in the network's prefix, such as `::3:1`, or a full address.";
      slaac = mkBoolOpt' false "Whether `v6` is a SLAAC token, rather than a static address.";

      name = mkOpt' str host.dns.name "DNS name for this address.";
      altNames = mkOpt' (listOf str) (optionals (config.name == host.dns.name) host.dns.altNames)
        "Extra DNS names for this address.";
      domain = mkOpt' (nullOr str)
        (if network.siteDomain != null then "${siteCode}.${network.siteDomain}" else network.domain)
        "DNS domain for this address.";
      visible = mkBoolOpt' true "Whether DNS includes this address.";
      genPTR = {
        v4 = mkBoolOpt' (ownPTR "a") "Whether to generate a PTR record for the IPv4 address.";
        v6 = mkBoolOpt' (ownPTR "aaaa") "Whether to generate a PTR record for the IPv6 address.";
      };

      mtu = mkOpt' (nullOr ints.unsigned) network.mtu "Interface MTU.";
      mask = {
        v4 = mkOpt' (nullOr ints.u8) (prefixLength network.prefix.v4) "IPv4 prefix length.";
        v6 = mkOpt' (nullOr ints.u8) (prefixLength network.prefix.v6) "IPv6 prefix length.";
      };
      gateway = {
        v4 = mkOpt' (nullOr str) (if ownGateway then null else gw.v4) "IPv4 gateway.";
        v6 = mkOpt' (nullOr str) (if ownGateway || gw.ra then null else gw.v6)
          "IPv6 gateway (null to use router advertisements).";
      };

      # TODO: Remove along with `allAssignments`
      old.key = mkOpt' str name "Name of the address's assignment.";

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

  hostOpts = with types; { name, config, ... }@args:
  let
    # An address or routed prefix by its key, for `dns.a` and `dns.aaaa`
    supplier = key:
      if key == null then null
      else if config.onLink ? ${key} then { inherit (config.onLink.${key}) address domain; genPTR = true; }
      else if config.routed ? ${key} then rec {
        r = config.routed.${key};
        address = let a = net.cidr.host 0 r.prefix; in
          if hasInfix ":" a then { v4 = null; v6 = a; } else { v4 = a; v6 = null; };
        inherit (config.onLink.${r.via}) domain;
        inherit (r) genPTR;
      }
      else null;
    canonical = {
      v4 = supplier config.dns.a;
      v6 = supplier config.dns.aaaa;
    };

    # One entry for each address's own name, and one for the canonical name if it's set separately
    names = filter (n: n.domain != null) (
      mapAttrsToList
        (key: a: {
          inherit (a) name altNames domain genPTR;
          inherit (a.address) v4;
          # TODO: Give colony's `<name>-routing` names their AAAA records along with per-interface names
          v6 = if v6Taken config key then null else a.address.v6;
        })
        (filterAttrs (_: a: a.visible) config.onLink) ++
      optional (canonical.v4 != null || canonical.v6 != null) {
        inherit (config.dns) name altNames;
        domain = canonical.v4.domain or canonical.v6.domain;
        v4 = canonical.v4.address.v4 or null;
        v6 = canonical.v6.address.v6 or null;
        genPTR = {
          v4 = canonical.v4.genPTR or false;
          v6 = canonical.v6.genPTR or false;
        };
      });

    networkSites = unique (filter (s: s != null)
      (map (a: cfg.networks.${a.network}.site or null) (attrValues config.onLink)));
  in
  {
    options = {
      kind = mkOpt' (enum [ "box" "vm" "container" "vip" "device" ]) "box" ''
        What the host is: a box, a VM or container (with a `parent`), a VIP (with `owners`) or
        another device.
      '';
      site = mkOpt' (nullOr str) (if length networkSites == 1 then head networkSites else null)
        "Site the host is at. Defaults to that of its networks.";
      parent = mkOpt' (nullOr str) null "Host this VM or container runs on.";
      owners = mkOpt' (listOf str) [ ] "Hosts this VIP floats between.";
      mac = mkOpt' (nullOr net.types.mac) null "MAC address. Networks with a DHCP server reserve the host's addresses for it.";

      onLink = mkOpt' (attrsOf (submodule (addressOpts { hostName = name; host = args.config; }))) { }
        "On-link addresses, usually by network.";
      routed = mkOpt' (attrsOf (submodule routedOpts)) { } "Prefixes routed to the host, by name.";

      names = mkOption {
        type = raw;
        readOnly = true;
        internal = true;
        description = "The host's DNS names, each with the addresses it resolves to.";
      };
      dns = {
        name = mkOpt' str name "Canonical DNS name.";
        altNames = mkOpt' (listOf str) [ ] "Extra DNS names, aliases of the canonical one.";
        a = mkOpt' (nullOr str) null ''
          Address (in `onLink`) or routed prefix (in `routed`) whose IPv4 address the canonical name
          resolves to, when that address has another name.
        '';
        aaaa = mkOpt' (nullOr str) null ''
          Address (in `onLink`) or routed prefix (in `routed`) whose IPv6 address the canonical name
          resolves to, when that address has another name.
        '';
      };
    };

    config = { inherit names; };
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
      siteDomain = mkOpt' (nullOr str) null ''
        For a network that spans sites, the domain under which each address is named by its host's
        site code (`<code>.<siteDomain>`), instead of `domain`.
      '';
      mtu = mkOpt' (nullOr ints.unsigned) null "MTU.";
      vlan = mkOpt' (nullOr ints.u16) null "802.1Q VLAN ID.";
      gateway = {
        host = mkOpt' (nullOr str) null "Host (usually a VIP) whose addresses on the network are its gateway.";
        v4 = mkOpt' (nullOr net.types.ipv4) (gwHost.v4 or null)
          "IPv4 gateway. Defaults to `host`'s address; set it for a gateway outside the inventory.";
        v6 = mkOpt' (nullOr net.types.ipv6) (gwHost.v6 or null)
          "IPv6 gateway. Defaults to `host`'s address; set it for a gateway outside the inventory.";
        ra = mkBoolOpt' false "Whether hosts get their IPv6 gateway from router advertisements instead.";
      };
    };
  };

  # `nixos.allAssignments`-style assignments for a host, for consumers not yet moved to the
  # inventory. A routed prefix becomes an assignment that carries the canonical name, with the
  # AAAA record's address.
  toAssignments = hostName: host:
  let
    # What the old options default to for an address without IPv6
    noV6 = {
      address = null;
      mask = 64;
      iid = null;
      gateway = null;
      genPTR = true;
    };
    ipv6Of = a: if a.address.v6 == null then noV6 else {
      address = a.address.v6;
      mask = a.mask.v6;
      iid = if a.slaac then a.v6 else null;
      gateway = a.gateway.v6;
      genPTR = a.genPTR.v6;
    };

    onLink = mapAttrs' (key: a: nameValuePair a.old.key {
      inherit (a) name altNames visible domain mtu;
      ipv4 = {
        address = if a.address.v4 != null then a.address.v4
          else throw "`${hostName}` has no IPv4 address, which `allAssignments` requires";
        mask = a.mask.v4;
        gateway = a.gateway.v4;
        genPTR = a.genPTR.v4;
      };
      ipv6 = if v6Taken host key then noV6 else ipv6Of a;
    }) host.onLink;

    routed = mapAttrs' (key: r:
      let
        aaaa = if host.dns.aaaa == null then null else host.onLink.${host.dns.aaaa} or null;
        v6 = if aaaa == null then noV6 else ipv6Of aaaa;
      in
      if host.dns.a != key
      then throw "`allAssignments` can't represent `${hostName}`'s routed prefix `${key}`"
      else nameValuePair r.old.key {
        inherit (host.dns) name altNames;
        visible = true;
        inherit (host.onLink.${r.via}) domain;
        mtu = null;
        ipv4 = {
          address = net.cidr.host 0 r.prefix;
          mask = net.cidr.length r.prefix;
          gateway = null;
          inherit (r) genPTR;
        };
        # The canonical name has the PTR record
        ipv6 = if r.old.ownsV6 then v6 // { genPTR = true; } else noV6 // { inherit (v6) address mask; };
      }) host.routed;
  in
  onLink // routed;
in
{
  imports = [
    ./mesh.nix
    ./tailscale.nix
    ./colony.nix
    ./home.nix
    ./britway.nix
    ./britnet.nix
  ];

  options.nixos.inventory = with types; {
    sites = mkOpt' (attrsOf (submodule {
      options.code = mkOpt' str null "Code that names the site in DNS, such as `dub1`.";
    })) { } "Sites, by name.";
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

      namesOf = host: unique (concatMap (n: map (l: "${l}.${n.domain}") ([ n.name ] ++ n.altNames)) host.names);
      dupNames = duplicates (concatMap namesOf hosts);

      refChecks = host: flatten [
        (mapAttrsToList (key: r: {
          assertion = host.onLink ? ${r.via};
          message = "Host `${host.name}`'s routed prefix `${key}` is via `${r.via}`, which it isn't on";
        }) host.routed)
        (map (fam: let src = host.dns.${fam}; in {
          assertion = src == null || host.onLink ? ${src} || host.routed ? ${src};
          message = "Host `${host.name}`'s `dns.${fam}` names neither one of its addresses nor a routed prefix";
        }) [ "a" "aaaa" ])
        (mapAttrsToList (key: a:
        let
          network = cfg.networks.${a.network};
          # `net.cidr.host` would silently move a full address into the prefix
          full = { v4 = !isInt a.v4; v6 = !hasPrefix "::" a.v6; };
          inNetwork = fam: {
            assertion = a.${fam} == null || (network.prefix.${fam} != null &&
              (full.${fam} -> net.cidr.contains a.${fam} network.prefix.${fam}));
            message = "Host `${host.name}`'s address ${toString a.${fam}} isn't in network `${a.network}`";
          };
        in
        [
          (inNetwork "v4")
          (inNetwork "v6")
          {
            assertion = a.slaac -> a.v6 != null;
            message = "Host `${host.name}` has a SLAAC token on `${key}` without `v6`";
          }
        ]) host.onLink)
        {
          assertion = elem host.kind [ "vm" "container" ] == (host.parent != null);
          message = "Host `${host.name}` needs a `parent` if (and only if) it is a VM or container";
        }
        {
          assertion = host.parent == null || cfg.hosts ? ${host.parent};
          message = "Host `${host.name}` has unknown parent `${toString host.parent}`";
        }
        {
          assertion = (host.kind == "vip") == (host.owners != [ ]);
          message = "Host `${host.name}` needs `owners` if (and only if) it is a VIP";
        }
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

    # Assignments are for boxes; nothing that reads them needs to know about other devices
    nixos.inventory.assignments = mapAttrs toAssignments (filterAttrs (_: h: h.kind != "device") cfg.hosts);
  };
}
