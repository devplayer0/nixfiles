{ lib, pkgs, config, ... }:
let
  inherit (lib)
    attrNames concatLists concatMap concatMapStringsSep concatStringsSep filter filterAttrs
    genAttrs head length literalMD mapAttrsToList mkDefault mkIf mkMerge mkOption optional
    optionals optionalString
    splitString;
  inherit (lib.my) mkOpt' mkBoolOpt' nullOrOpt';

  cfg = config.my.bgp;

  families = [ "ipv4" "ipv6" ];
  familyOf = addr: if lib.my.isIPv6 addr then "ipv6" else "ipv4";
  short = family: if family == "ipv4" then "4" else "6";

  # Per role: local preference, the `(asn, 1, x)` community marking where routes were learned, and
  # import limits
  roles = {
    upstream = {
      preference = 100;
      learned = 1;
      # A full table, with room to grow; a jump past this is logged rather than cut off
      maxPrefix = { ipv4 = 1500000; ipv6 = 400000; };
      limitAction = "warn";
    };
    routeServer = {
      preference = 110;
      learned = 2;
      maxPrefix = { };
      limitAction = "restart";
      peeringdb = true;
    };
    peer = {
      preference = 120;
      learned = 3;
      maxPrefix = { };
      limitAction = "restart";
      peeringdb = true;
    };
    # Monitoring sessions (e.g. bgp.tools): we send everything and accept nothing
    collector = { };
  };

  # iBGP with the other mesh routers: below statics (200), above every external session
  ibgpPreference = 150;
  ibgpLearned = 4;

  prefixOpts = with lib.types; {
    options = {
      announce = mkBoolOpt' true "Whether to announce this prefix to external sessions.";
      announceTo = nullOrOpt' (listOf str)
        "Sessions to announce this prefix to, rather than every external session.";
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
      role = mkOpt' (enum (attrNames roles)) "peer" ''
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

  enabledSessions = filterAttrs (_: s: s.enable) cfg.sessions;

  prefixesOf = family: attrs: filter (p: familyOf p == family) (attrNames attrs);
  prefixSet = ps: "[ ${concatStringsSep ", " ps} ]";

  ownSet = family: prefixSet (prefixesOf family cfg.prefixes);
  # Families we have prefixes in (BIRD rejects empty sets)
  ownFamilies = filter (family: prefixesOf family cfg.prefixes != [ ]) families;

  announcedTo = name: family: prefixesOf family (filterAttrs
    (_: p: p.announce && (p.announceTo == null || builtins.elem name p.announceTo))
    cfg.prefixes);

  rpkiEnabled = cfg.rpki.validators != { };

  ibgpEnabled = cfg.ibgp.enable && cfg.ibgp.peers != { };
  # Sessions by peer and family, for each family the peer has an address in
  ibgpSessions = concatLists (mapAttrsToList
    (name: peer: map (family: { inherit name peer family; })
      (filter (family: peer.neighbor.${family} != null) families))
    cfg.ibgp.peers);
  originatedIn = family: filter (p: familyOf p == family) cfg.ibgp.originate;
  internalOnly = family: filter (p: !(cfg.prefixes ? ${p})) (originatedIn family);

  # Our routing policy for the RIPE Database: per neighbor network, the group it's listed under and
  # an import filter per family. Upstream sessions accept anything, others the neighbor's AS-set.
  rpslRank = [ "upstream" "routeServer" "peer" ];
  rpslImport = s:
    if s.role == "upstream" then "ANY"
    else if s.asSet == null then "AS${toString s.asn}"
    # RPSL filters name the set without its registry
    else concatMapStringsSep " OR " (set: lib.last (splitString "::" set))
      (filter (set: set != "") (splitString " " s.asSet));
  rpsl = lib.mapAttrs
    (asn: ss:
      let
        ranked = lib.sortOn (s: lib.lists.findFirstIndex (r: r == s.role) 0 rpslRank) ss;
        main = head ranked;
      in
      {
        asn = lib.toInt asn;
        name = main.network;
        group = main.role;
        imports = lib.listToAttrs (concatMap
          (family:
            let carrying = filter (s: builtins.elem family s.families) ranked;
            in optional (carrying != [ ]) (lib.nameValuePair family (rpslImport (head carrying))))
          families);
      })
    (lib.groupBy (s: toString (if s.publicAsn != null then s.publicAsn else s.asn))
      (lib.attrValues (filterAttrs (_: s: s.role != "collector") enabledSessions)));

  # Config is built as lists of lines so nested blocks indent cleanly
  indent = map (l: if l == "" then "" else "  ${l}");
  block = header: body: [ "${header} {" ] ++ indent body ++ [ "}" ];
  # Channel and filter blocks inside a protocol end with `};`
  block' = header: body: [ "${header} {" ] ++ indent body ++ [ "};" ];
  optionalLines = cond: lines: if cond then lines else [ ];

  staticProtocol = family:
    let
      statics = filterAttrs (p: _: familyOf p == family) cfg.statics;
      route = prefix: s:
        if s.unreachable then "route ${prefix} unreachable;"
        else if s.interface != null then ''route ${prefix} via "${s.interface}";''
        else "route ${prefix} via ${s.gateway};";
    in
    block "protocol static static${short family}" (
      mapAttrsToList route statics
      ++ block' family (
        (if cfg.site == null then [ "import all;" ] else block' "import filter" (
          [ "# Mark our own prefixes, and ones we announce over iBGP, as originated here" ]
          ++ map
            (ps: "if net ~ ${prefixSet ps} then bgp_large_community.add((${toString cfg.asn}, 2, ${toString cfg.site}));")
            (filter (ps: ps != [ ]) [ (prefixesOf family cfg.prefixes) (originatedIn family) ])
          ++ [ "accept;" ]
        ))
        ++ [ "export none;" ]
      )
    );

  kernelProtocol = family:
    let
      kcfg = cfg.kernel.${family};
      kernelStatics = prefixesOf family (filterAttrs (_: s: s.install) cfg.statics);
    in
    block "protocol kernel kernel${short family}" (block' family (
      [ "import none;" ]
      ++ block' "export filter" (
        optionalLines (kernelStatics != [ ]) [
          "if source = RTS_STATIC && net ~ ${prefixSet kernelStatics} then accept;"
        ]
        ++ optionalLines (ibgpEnabled && cfg.ibgp.install) [
          "if source = RTS_BGP && bgp_large_community ~ [(${asn'}, 1, ${toString ibgpLearned})] then accept;"
        ]
        ++ optionalLines kcfg.installBgp (block "if source = RTS_BGP then" (
          optionalLines (kcfg.sourceAddress != null) [
            "# Our own traffic shouldn't come from a peering LAN address"
            "krt_prefsrc = ${kcfg.sourceAddress};"
          ]
          ++ [ "accept;" ]
        ))
        ++ [ "reject;" ]
      )
    ));

  channel = name: s: family:
    let
      role = roles.${s.role};
      announced = announcedTo name family;
      preference = if s.preference != null then s.preference else role.preference;
      maxPrefix = if s.maxPrefix.${family} != null then s.maxPrefix.${family} else role.maxPrefix.${family} or null;
      limitAction = if s.limitAction != null then s.limitAction else role.limitAction;
      # With an origin site set, external export also needs a community saying one of our routers
      # originated it: here, or at another site and learned over iBGP
      exportCond = "net ~ ${prefixSet announced}"
        + optionalString (cfg.site != null) " && bgp_large_community ~ [(${asn'}, 2, *)]";
    in
    block' family (if s.role == "collector" then [
      "import none;"
      # Everything but the internal routes iBGP carries
      ("export where "
        + (if builtins.elem family ownFamilies
          then "(!(bgp_large_community ~ [(${asn'}, 1, ${toString ibgpLearned})]) || net ~ ${ownSet family})"
          else "!(bgp_large_community ~ [(${asn'}, 1, ${toString ibgpLearned})])")
        + optionalString (internalOnly family != [ ]) " && !(net ~ ${prefixSet (internalOnly family)})"
        + ";")
      "add paths tx;"
    ] else [
      "import keep filtered;"
    ] ++ optionalLines rpkiEnabled [
      "# Keeps received routes so ROA changes re-run the import filter"
      "import table on;"
    ] ++ [
      "import filter ${importFilterName name s};"
    ] ++ optionalLines (maxPrefix != null) [
      "import limit ${toString maxPrefix} action ${limitAction};"
    ] ++ [
      (if announced == [ ] then "export none;" else "export where ${exportCond};")
      "preference ${toString preference};"
    ]);

  # e.g. `LUJE.net (on Frys-IX, IPv4)`
  description = s:
    let
      details = optional (s.ixp != null) "on ${s.ixp}"
        ++ optional (length s.families == 1) (familyLabels.${head s.families});
    in
    s.label + optionalString (details != [ ]) " (${concatStringsSep ", " details})";
  familyLabels = { ipv4 = "IPv4"; ipv6 = "IPv6"; };

  sessionProtocol = name: s: block "protocol bgp ${name}" (
    [
      ''description "${description s}";''
      "local ${optionalString (s.localAddress != null) "${s.localAddress} "}as ${toString cfg.asn};"
      "neighbor ${s.neighbor} as ${toString s.asn};"
      (if s.multihop == null then "direct;"
      else if s.multihop == true then "multihop;"
      else "multihop ${toString s.multihop};")
    ]
    ++ optionalLines (s.sourceAddress != null) [ "source address ${s.sourceAddress};" ]
    ++ optionalLines (cfg.allowLocalAs && s.role != "collector") [ "allow local as;" ]
    ++ optionalLines s.ttlSecurity [ "ttl security on;" ]
    ++ optionalLines (s.localRole != null) [ "local role ${s.localRole};" ]
    ++ optionalLines (s.passwordFile != null) [
      # The included file holds the quoted password
      "password"
      ''include "${name}-password.conf";;''
      "authentication md5;"
    ]
    ++ concatMap (channel name s) s.families
    ++ optionalLines (s.extraConfig != "") (splitString "\n" s.extraConfig)
  );

  # Routes from other mesh routers keep their origin community, and are marked as learned over iBGP
  ibgpImport = block "filter ibgp_import" (
    block "case net.type" (map
      (family: let accept = cfg.ibgp.accept.${family}; in
        "NET_IP${short family}: "
        + (if accept == [ ] then "reject;" else "if !(${inSpace accept}) then reject;"))
      families)
    ++ optionalLines (cfg.ibgp.ignore != [ ]) [
      "# Reached some other way from here"
      "if ${inSpace cfg.ibgp.ignore} then reject;"
    ]
    ++ [
      "bgp_large_community.add((${asn'}, 1, ${toString ibgpLearned}));"
      "accept;"
    ]
  );

  # One session per family with each peer
  ibgpProtocol = { name, peer, family }:
    let
      originated = originatedIn family;
      nextHop = cfg.ibgp.nextHop.${family};
      localAddress = cfg.ibgp.localAddress.${family};
    in
    block "protocol bgp ibgp${short family}_${name}" (
      [
        ''description "${name} (iBGP, ${familyLabels.${family}})";''
        "local ${optionalString (localAddress != null) "${localAddress} "}as ${asn'};"
        "neighbor ${peer.neighbor.${family}} as ${asn'};"
        ''interface "${peer.interface}";''
        "direct;"
      ]
      ++ block' family [
        "gateway direct;"
        "import filter ibgp_import;"
        (if originated == [ ] then "export none;"
        else "export where source = RTS_STATIC && net ~ ${prefixSet originated};")
        (if nextHop == null then "next hop self;" else "next hop address ${nextHop};")
        "preference ${toString ibgpPreference};"
      ]
    );

  rpkiConfig = [
    "roa4 table rpki4;"
    "roa6 table rpki6;"
    ""
  ]
  ++ concatLists (mapAttrsToList
    (name: v: block "protocol rpki rpki_${name}" [
      "roa4 { table rpki4; };"
      "roa6 { table rpki6; };"
      "remote ${v.address} port ${toString v.port};"
      "# Keep the last data for 2 days if the validator goes away"
      "retry keep 90;"
      "refresh keep 900;"
      "expire keep 172800;"
    ] ++ [ "" ])
    cfg.rpki.validators)
  ++ block "function rpki_invalid() -> bool" (
    block "case net.type" [
      "NET_IP4: return roa_check(rpki4, net, bgp_path.last_nonaggregated) = ROA_INVALID;"
      "NET_IP6: return roa_check(rpki6, net, bgp_path.last_nonaggregated) = ROA_INVALID;"
    ]
    ++ [ "return false;" ]
  );

  asn' = toString cfg.asn;

  # Routes no external session should send us (our own prefixes, bogons, RPKI invalid), and ones
  # that don't belong in the global table: prefixes too long or too short, and paths that are
  # empty, absurdly long or contain bogon ASNs
  bogonConfig = [
    "define BOGON_ASNS = [ ${concatStringsSep ", " bogonAsns} ];"
    "define BOGON_PREFIXES_4 = ${prefixSet bogonPrefixes.ipv4};"
    "define BOGON_PREFIXES_6 = ${prefixSet bogonPrefixes.ipv6};"
    ""
  ] ++ block "function bgp_unwanted() -> bool" (
    optionalLines (ownFamilies != [ ]) [
      "if ${concatMapStringsSep " || " (family: "net ~ ${ownSet family}") ownFamilies} then return true;"
    ]
    ++ block "case net.type" [
      "NET_IP4: if net ~ BOGON_PREFIXES_4 then return true;"
      "NET_IP6: if !(net ~ [ 2000::/3+ ]) || net ~ BOGON_PREFIXES_6 then return true;"
    ]
    ++ optionalLines rpkiEnabled [ "if rpki_invalid() then return true;" ]
    ++ [ "return false;" ]
  ) ++ [ "" ] ++ block "function bgp_implausible() -> bool" (
    block "case net.type" [
      "NET_IP4: if net.len < 8 || net.len > 24 then return true;"
      "NET_IP6: if net.len < 16 || net.len > 48 then return true;"
    ]
    ++ [
      "if bgp_path.len = 0 || bgp_path.len > 100 then return true;"
      "if bgp_path ~ [= * BOGON_ASNS * =] then return true;"
      "return false;"
    ]
  );

  # Reserved for documentation, private use or AS_TRANS, or not yet allocated
  bogonAsns = [ "0" "23456" "64496..131071" "4200000000..4294967295" ];
  bogonPrefixes = {
    ipv4 = [
      "0.0.0.0/8+"
      "10.0.0.0/8+"
      "100.64.0.0/10+"
      "127.0.0.0/8+"
      "169.254.0.0/16+"
      "172.16.0.0/12+"
      "192.0.0.0/24+"
      "192.0.2.0/24+"
      "192.88.99.0/24+"
      "192.168.0.0/16+"
      "198.18.0.0/15+"
      "198.51.100.0/24+"
      "203.0.113.0/24+"
      "224.0.0.0/4+"
      "240.0.0.0/4+"
    ];
    # Within 2000::/3, which is all that's checked otherwise
    ipv6 = [
      "2001::/32{33,128}"
      "2001:2::/48+"
      "2001:10::/28+"
      "2001:db8::/32+"
      "2002::/16+"
      "3ffe::/16+"
      "3fff::/20+"
    ];
  };

  # Sessions that strip ASNs, accept a neighbor's internal routes or check IRR get a filter of
  # their own; the rest share their role's
  ownFilter = s: s.stripAsns != [ ] || s.neighborSpace != [ ] || s.irr != "off";
  importFilterName = name: s: if ownFilter s then "bgp_import_${name}" else "bgp_import_${s.role}";
  importFilter = name: { role, stripAsns ? [ ], neighborSpace ? [ ], irr ? "off", asn ? null, ... }: block "filter ${name}" (
    optionalLines (stripAsns != [ ]) [
      "bgp_path.delete([ ${concatMapStringsSep ", " toString stripAsns} ]);"
    ]
    ++ [ "if bgp_unwanted() then reject;" ]
    ++ (if neighborSpace == [ ] then [ "if bgp_implausible() then reject;" ] else [
      "# The neighbor's internal routes"
      "if !(${inSpace neighborSpace}) && bgp_implausible() then reject;"
    ])
    ++ [
      ""
      "# Our own communities only mean something when we set them"
      "bgp_large_community.delete([(${asn'}, *, *)]);"
      "bgp_large_community.add((${asn'}, 1, ${toString roles.${role}.learned}));"
    ]
    ++ optionalLines (irr != "off") ([ "" "# Outside the neighbor's IRR prefix list" ]
      ++ block "case net.type" (map
      (family:
        let action = if irr == "enforce" then "reject" else "bgp_large_community.add((${asn'}, 3, 1))";
        in "NET_IP${short family}: if !(net ~ ${irrSet asn family}) then ${action};")
      families))
    ++ [ "accept;" ]
  );

  # BIRD prefix sets can't mix families
  inSpace = space: concatMapStringsSep " || "
    (family: "net ~ ${prefixSet (map (p: "${p}+") (filter (p: familyOf p == family) space))}")
    (filter (family: lib.any (p: familyOf p == family) space) families);
  importFilters =
    let
      external = filterAttrs (_: s: s.role != "collector") enabledSessions;
      roleNames = lib.unique (mapAttrsToList (_: s: s.role) (filterAttrs (_: s: !ownFilter s) external));
    in
    map (role: importFilter "bgp_import_${role}" { inherit role; }) roleNames
    ++ mapAttrsToList (name: s: importFilter (importFilterName name s) s) (filterAttrs (_: ownFilter) external);

  # IRR prefix lists, one include file per network, fetched by `bird-irr` into its state directory
  irrSessions = filterAttrs (_: s: s.role != "collector" && s.irr != "off") enabledSessions;
  irrNetworks = lib.listToAttrs (mapAttrsToList (_: s: lib.nameValuePair (toString s.asn) s.asSet) irrSessions);
  irrSet = asn: family: "IRR_AS${toString asn}_${short family}";
  irrDir = "/var/lib/bird-irr";
  irrIncludes = map (asn: ''include "irr/AS${asn}.conf";'') (attrNames irrNetworks);
  # Until a list is fetched, a network's routes match nothing (and are rejected or tagged)
  irrPlaceholder = asn:
    "define ${irrSet asn "ipv4"} = [ 0.0.0.0/32 ];\ndefine ${irrSet asn "ipv6"} = [ ::/128 ];";
  irrPlaceholders = dir: concatStringsSep "\n" (mapAttrsToList
    (asn: _: ''[ -e ${dir}/AS${asn}.conf ] || printf '${irrPlaceholder asn}\n' > ${dir}/AS${asn}.conf'')
    irrNetworks);

  irrFetch = pkgs.writeShellApplication {
    name = "bird-irr";
    runtimeInputs = with pkgs; [ bgpq4 cfg.package systemd ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./irr.py} \
        ${pkgs.writeText "bird-irr-networks.json" (builtins.toJSON irrNetworks)} ${irrDir} /etc/bird/bird.conf
    '';
  };

  sections = [
    [
      ''router id from "${cfg.routerIdFrom}";''
      "timeformat protocol iso long;"
    ]
    (optionalLines rpkiEnabled rpkiConfig)
    bogonConfig
    irrIncludes
  ]
  ++ importFilters
  ++ optional ibgpEnabled ibgpImport
  ++ [
    ([ "protocol device {}" ] ++ optionals (cfg.directInterfaces != [ ]) (block "protocol direct" [
      "interface ${concatMapStringsSep ", " (i: ''"${i}"'') cfg.directInterfaces};"
      "ipv4;"
      "ipv6;"
    ]))
  ]
  ++ map staticProtocol families
  ++ map kernelProtocol families
  ++ mapAttrsToList sessionProtocol enabledSessions
  ++ optionals ibgpEnabled (map ibgpProtocol ibgpSessions);

  birdConfig = concatMapStringsSep "\n\n" (concatStringsSep "\n") (filter (l: l != [ ]) sections)
    + "\n" + optionalString (cfg.extraConfig != "") "\n${cfg.extraConfig}";

  passwordSessions = filterAttrs (_: s: s.passwordFile != null) enabledSessions;
  dummyPasswords = concatStringsSep "\n"
    (mapAttrsToList (name: _: "echo '\"dummy\"' > ${name}-password.conf") passwordSessions);

  # Stand-ins for the files BIRD includes from outside the store
  checkIncludes = ''
    ${dummyPasswords}
    mkdir -p irr
    ${irrPlaceholders "irr"}
  '';

  # Generated config must parse with both BIRD 2 and BIRD 3
  checkWith = bird: pkgs.runCommand "bird-config-check-${bird.name}" { } ''
    cp ${config.environment.etc."bird/bird.conf".source} bird.conf
    ${checkIncludes}
    ${bird}/bin/bird -d -p -c bird.conf
    touch $out
  '';
in
{
  options.my.bgp = with lib.types; {
    enable = mkBoolOpt' false "Whether to run BIRD as a BGP router.";
    package = mkOpt' package pkgs.bird3 "BIRD package to run.";
    asn = mkOpt' ints.unsigned lib.my.c.as211024.asn "Our AS number.";
    routerIdFrom = mkOpt' str null "Interface whose address is used as the router ID.";
    site = nullOrOpt' ints.unsigned ''
      Site number (from `lib.my.c.as211024.bgpSites`) for the `(asn, 2, site)` community marking
      prefixes originated here. When set, only prefixes carrying an origin community (from any
      site, as routes learned over iBGP keep theirs) are announced externally.
    '';
    allowLocalAs = mkBoolOpt' false ''
      Whether to accept routes with our own AS in the path from external sessions (they're still
      rejected for our own prefixes).
    '';

    prefixes = mkOpt' (attrsOf (submodule prefixOpts)) { } ''
      Our own prefixes, by CIDR. They're never accepted from outside; ones with `announce` go out
      to external sessions, exactly as listed, when there's a route for them.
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
      originate = mkOpt' (listOf str) [ ] ''
        Prefixes to announce to the other mesh routers, each with a route in `statics`. They only
        go to external sessions if they're also in `prefixes`.
      '';
      nextHop = genAttrs families (family: nullOrOpt' str ''
        Next hop to announce over iBGP for ${family} routes, rather than our own address.
      '');
      install = mkBoolOpt' true "Whether to install routes learned over iBGP into the kernel's routing table.";
      ignore = mkOpt' (listOf str) [ ] ''
        Prefixes (and anything within them) to reject from iBGP, for ones this router reaches
        some other way.
      '';
    };
    directInterfaces = mkOpt' (listOf str) [ ] "Interfaces to import connected routes from.";

    kernel = genAttrs families (_: {
      installBgp = mkBoolOpt' false "Whether to install BGP-learned routes into the kernel's routing table.";
      sourceAddress = nullOrOpt' str "Source address (`krt_prefsrc`) for BGP-learned routes.";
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
    extraConfig = mkOpt' lines "" "Extra BIRD config.";
  };

  config = mkIf cfg.enable {
    assertions = mapAttrsToList
      (prefix: s: {
        assertion = lib.count (x: x) [ (s.interface != null) (s.gateway != null) s.unreachable ] == 1;
        message = "my.bgp.statics.\"${prefix}\" needs exactly one of `interface`, `gateway` and `unreachable`";
      })
      cfg.statics
    ++ map
      (prefix: {
        assertion = cfg.statics ? ${prefix};
        message = "my.bgp.ibgp.originate has ${prefix}, which needs a route in my.bgp.statics";
      })
      cfg.ibgp.originate
    ++ map
      ({ name, family, ... }: {
        assertion = cfg.ibgp.localAddress.${family} != null;
        message = "my.bgp.ibgp.peers.${name} has a ${family} neighbor, which needs my.bgp.ibgp.localAddress.${family}";
      })
      (optionals cfg.ibgp.enable ibgpSessions)
    ++ mapAttrsToList
      (name: s: {
        assertion = s.asSet != null;
        message = "my.bgp.sessions.${name} needs an `asSet` for IRR filtering";
      })
      irrSessions;

    environment.etc = mkMerge (mapAttrsToList
      (name: s: { "bird/${name}-password.conf".source = s.passwordFile; })
      passwordSessions
    ++ [ (mkIf (irrNetworks != { }) { "bird/irr".source = irrDir; }) ]);

    services.bird = {
      enable = true;
      inherit (cfg) package;
      preCheckConfig = checkIncludes;
      config = birdConfig;
    };

    system.checks = map checkWith [ pkgs.bird2 pkgs.bird3 ];

    # With a source address from another interface, ARP requests would otherwise ask from that
    # address, which shared LANs such as IXPs see as ARPing out of network
    boot.kernel.sysctl = mkIf (cfg.kernel.ipv4.sourceAddress != null) {
      "net.ipv4.conf.all.arp_announce" = mkDefault 2;
    };

    my.bgp.rpsl = rpsl;

    my.firewall.extraRules = mkIf ibgpEnabled ''
      table inet filter {
        chain input {
          ${concatStringsSep "\n" (mapAttrsToList
            (_: peer: lib.my.nft.matchSaddr { v4 = peer.neighbor.ipv4; v6 = peer.neighbor.ipv6; }
              "iifname ${peer.interface} tcp dport bgp accept")
            cfg.ibgp.peers)}
        }
      }
    '';

    systemd = mkIf (irrNetworks != { }) {
      # BIRD doesn't wait for IRR servers: it starts with the last lists, or placeholders
      services.bird.serviceConfig.ExecStartPre = [
        "+${pkgs.writeShellScript "bird-irr-placeholders" ''
          mkdir -p ${irrDir}
          ${irrPlaceholders irrDir}
        ''}"
      ];

      # The first fetch runs at boot; the timer only randomises the periodic ones
      services.bird-irr = {
        description = "Fetch IRR prefix lists for BIRD";
        wantedBy = [ "multi-user.target" ];
        wants = [ "network-online.target" ];
        after = [ "network-online.target" "bird.service" ];
        serviceConfig = {
          Type = "oneshot";
          ExecStart = lib.getExe irrFetch;
          StateDirectory = "bird-irr";
        };
      };
      timers.bird-irr = {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnUnitActiveSec = "6h";
          RandomizedDelaySec = "30min";
        };
      };
    };
    my.tmproot.persistence.config.directories = mkIf (irrNetworks != { }) [ irrDir ];
  };
}
