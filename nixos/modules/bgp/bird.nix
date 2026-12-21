# BIRD config generated from `my.bgp` (`text`), and its BGP sessions in order (`sessions`)
{ lib, cfg, sessions, ibgpSessions, irrLists, util }:
let
  inherit (lib)
    attrNames concatMap concatMapStringsSep concatStringsSep filter filterAttrs genAttrs head length
    mapAttrsToList optional optionalAttrs optionalString splitString;
  inherit (util)
    families familyOf short familyLabels prefixesOf roles block block' optionalLines prefixSet
    bogonAsns bogonPrefixes;
  inherit (util.expr) true' atom not allOf anyOf netIn netWithin hasCommunity ifThen exportWhere;

  # Inputs

  asn' = toString cfg.asn;
  communities = {
    # `(asn, 1, x)`: where a route was learned, by role
    learned = role: "(${asn'}, 1, ${toString roles.${role}.learned})";
    # `(asn, 2, site)`: originated by one of our routers, at a site or `*` for any
    originatedAt = site: "(${asn'}, 2, ${site})";
    outsideIrr = "(${asn'}, 3, 1)";
    ours = "(${asn'}, *, *)";
  };

  # Our prefixes and static routes, by family
  prefixes = genAttrs families (family: {
    own = prefixesOf family cfg.prefixes;
    statics = filterAttrs (p: _: familyOf p == family) cfg.statics;
    installed = prefixesOf family (filterAttrs (_: s: s.install) cfg.statics);
  });
  announcedTo = s: family: prefixesOf family (filterAttrs
    (_: p: p.announce && (p.announceTo == null || builtins.elem s.network p.announceTo))
    cfg.prefixes);
  announcedExternally = family: prefixesOf family (filterAttrs (_: p: p.announce) cfg.prefixes);
  announcedOverIbgp = family: prefixesOf family (filterAttrs (_: p: p.ibgp) cfg.prefixes);
  ibgpOnly = family: prefixesOf family (filterAttrs (_: p: p.ibgp && !p.announce) cfg.prefixes);

  ibgpEnabled = ibgpSessions != [ ];
  learnedOverIbgp = hasCommunity (communities.learned "ibgp");

  rpkiEnabled = cfg.rpki.validators != { };
  # Sessions that strip ASNs, accept a neighbor's internal routes or check IRR get an import filter
  # of their own; the rest share their role's
  external = filterAttrs (_: s: s.role != "collector") sessions;
  ownFilter = s: s.stripAsns != [ ] || s.neighborSpace != [ ] || s.irr != "off";
  importFilterName = name: s: if ownFilter s then "bgp_import_${name}" else "bgp_import_${s.role}";

  commented = comment: lines: optionalLines (lines != [ ]) ([ "# ${comment}" ] ++ lines);

  # Global definitions

  header = [
    (if cfg.routerId != null then "router id ${cfg.routerId};" else ''router id from "${cfg.routerIdFrom}";'')
    "timeformat protocol iso long;"
  ];

  rpkiConfig = [
    "roa4 table rpki4;"
    "roa6 table rpki6;"
    ""
  ]
  ++ concatMap
    (v: block "protocol rpki rpki_${v.name}" [
      "roa4 { table rpki4; };"
      "roa6 { table rpki6; };"
      "remote ${v.value.address} port ${toString v.value.port};"
      "# Keep the last data for 2 days if the validator goes away"
      "retry keep 90;"
      "refresh keep 900;"
      "expire keep 172800;"
    ] ++ [ "" ])
    (lib.attrsToList cfg.rpki.validators)
  ++ block "function rpki_invalid() -> bool" (
    block "case net.type" [
      "NET_IP4: return roa_check(rpki4, net, bgp_path.last_nonaggregated) = ROA_INVALID;"
      "NET_IP6: return roa_check(rpki6, net, bgp_path.last_nonaggregated) = ROA_INVALID;"
    ]
    ++ [ "return false;" ]
  );

  # Routes no external session should send us (within our own prefixes, bogons, RPKI invalid),
  # and ones that don't belong in the global table: prefixes too long or too short, and paths that
  # are empty, absurdly long or contain bogon ASNs
  bogonConfig = [
    "define BOGON_ASNS = [ ${concatStringsSep ", " bogonAsns} ];"
    "define BOGON_PREFIXES_4 = ${prefixSet bogonPrefixes.ipv4};"
    "define BOGON_PREFIXES_6 = ${prefixSet bogonPrefixes.ipv6};"
    ""
  ] ++ block "function bgp_unwanted() -> bool" (
    ifThen (netWithin (attrNames cfg.prefixes)) "return true"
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

  # Import filters for external sessions

  importFilter = name: { role, stripAsns, neighborSpace, irr ? "off", asn ? null, ... }: block "filter ${name}" (
    optionalLines (stripAsns != [ ]) [
      "bgp_path.delete([ ${concatMapStringsSep ", " toString stripAsns} ]);"
    ]
    ++ optionalLines cfg.allowLocalAs (commented "Kept, but never used: a path through us is a loop, or poisoned"
      [ "if bgp_path ~ [= * ${asn'} * =] then reject;" ])
    ++ [ "if bgp_unwanted() then reject;" ]
    ++ (if neighborSpace == [ ] then [ "if bgp_implausible() then reject;" ] else
      commented "The neighbor's internal routes"
        (ifThen (allOf [ (not (netWithin neighborSpace)) (atom "bgp_implausible()") ]) "reject"))
    ++ [
      ""
      "# Our own communities only mean something when we set them"
      "bgp_large_community.delete([${communities.ours}]);"
      "bgp_large_community.add(${communities.learned role});"
    ]
    ++ optionalLines (irr != "off") ([ "" "# Outside the neighbor's IRR prefix list" ]
      ++ block "case net.type" (map
      (family:
        let action = if irr == "enforce" then "reject" else "bgp_large_community.add(${communities.outsideIrr})";
        in "NET_IP${short family}: if !(net ~ ${irrLists.setName asn family}) then ${action};")
      families))
    ++ [ "accept;" ]
  );

  importFilters =
    let
      shared = filterAttrs (_: s: !ownFilter s) external;
      sharedRoles = lib.unique (mapAttrsToList (_: s: s.role) shared);
    in
    map (role: importFilter "bgp_import_${role}" { inherit role; stripAsns = [ ]; neighborSpace = [ ]; }) sharedRoles
    ++ mapAttrsToList (name: s: importFilter (importFilterName name s) s) (filterAttrs (_: ownFilter) external);

  # Protocols

  # BIRD rejects an empty interface list
  deviceProtocols = [ "protocol device {}" ] ++ optionalLines (cfg.directInterfaces != [ ]) (block "protocol direct" [
    "interface ${concatMapStringsSep ", " (i: ''"${i}"'') cfg.directInterfaces};"
    "ipv4;"
    "ipv6;"
  ]);

  staticProtocol = family:
    let
      route = prefix: s:
        if s.unreachable then "route ${prefix} unreachable;"
        else if s.interface != null then ''route ${prefix} via "${s.interface}";''
        else "route ${prefix} via ${s.gateway};";
    in
    block "protocol static static${short family}" (
      mapAttrsToList route prefixes.${family}.statics
      ++ block' family (
        (if cfg.site == null then [ "import all;" ] else block' "import filter" (
          commented "Mark our own prefixes as originated here" (ifThen
            (netIn prefixes.${family}.own)
            "bgp_large_community.add(${communities.originatedAt (toString cfg.site)})")
          ++ [ "accept;" ]
        ))
        ++ [ "export none;" ]
      )
    );

  kernelProtocol = family:
    let
      kcfg = cfg.kernel.${family};
    in
    block "protocol kernel kernel${short family}" (block' family (
      [ "import none;" ]
      ++ block' "export filter" (
        ifThen (allOf [ (atom "source = RTS_STATIC") (netIn prefixes.${family}.installed) ]) "accept"
        ++ optionalLines (ibgpEnabled && kcfg.install.ibgp)
          (ifThen (allOf [ (atom "source = RTS_BGP") learnedOverIbgp ]) "accept")
        ++ optionalLines kcfg.install.external (block "if source = RTS_BGP then" (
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
      preference = if s.preference != null then s.preference else role.preference;
      maxPrefix = if s.maxPrefix.${family} != null then s.maxPrefix.${family} else role.maxPrefix.${family} or null;
      limitAction = if s.limitAction != null then s.limitAction else role.limitAction;
      # With an origin site set, external export also needs a community saying one of our routers
      # originated it: here, or at another site and learned over iBGP
      exportCond = allOf [
        (netIn (announcedTo s family))
        (if cfg.site != null then hasCommunity (communities.originatedAt "*") else true')
      ];
    in
    if s.role == "collector" then [
      "import none;"
      # Everything but the internal routes iBGP carries, so routes from iBGP only for prefixes we
      # announce
      (exportWhere (allOf [
        (if ibgpEnabled then anyOf [ (not learnedOverIbgp) (netIn (announcedExternally family)) ] else true')
        (not (netIn (ibgpOnly family)))
      ]))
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
      (exportWhere exportCond)
      "preference ${toString preference};"
    ];

  # e.g. `LUJE.net (on Frys-IX, IPv4)`
  description = s:
    let
      details = optional (s.ixp != null) "on ${s.ixp}"
        ++ optional (length s.families == 1) (familyLabels.${head s.families});
    in
    s.label + optionalString (details != [ ]) " (${concatStringsSep ", " details})";

  # A BGP session, external or iBGP: who it's with, its session-level options, then a channel for
  # each family
  bgpProtocol = { name, description, localAddress, neighbor, asn, options, families, channel, extraConfig ? "" }:
    block "protocol bgp ${name}" (
      [
        ''description "${description}";''
        "local ${optionalString (localAddress != null) "${localAddress} "}as ${asn'};"
        "neighbor ${neighbor} as ${toString asn};"
      ]
      ++ options
      ++ concatMap (family: block' family (channel family)) families
      ++ optionalLines (extraConfig != "") (splitString "\n" extraConfig)
    );

  sessionProtocol = name: s: bgpProtocol {
    inherit name;
    description = description s;
    inherit (s) localAddress neighbor asn families extraConfig;
    options = [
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
    ];
    channel = channel name s;
  };

  # iBGP with our other routers

  # Routes from other routers keep their origin community, and are marked as learned over iBGP
  ibgpImport = block "filter ibgp_import" (
    block "case net.type" (map
      (family: "NET_IP${short family}: "
        + head (ifThen (not (netWithin cfg.ibgp.accept.${family})) "reject"))
      families)
    ++ commented "Reached some other way from here" (ifThen (netWithin cfg.ibgp.ignore) "reject")
    ++ [
      "bgp_large_community.add(${communities.learned "ibgp"});"
      "accept;"
    ]
  );

  ibgpName = { name, family, ... }: "ibgp${short family}_${name}";
  ibgpDescription = { name, family, ... }: "${name} (iBGP, ${familyLabels.${family}})";

  ibgpProtocol = { name, peer, family }@s:
    let
      nextHop = cfg.ibgp.nextHop.${family};
    in
    bgpProtocol {
      name = ibgpName s;
      description = ibgpDescription s;
      localAddress = cfg.ibgp.localAddress.${family};
      neighbor = peer.neighbor.${family};
      inherit (cfg) asn;
      options = [
        ''interface "${peer.interface}";''
        "direct;"
      ]
      ++ optionalLines cfg.ibgp.bfd.enable [ "bfd on;" ]
      ++ optionalLines (cfg.ibgp.holdTime != null) [ "hold time ${toString cfg.ibgp.holdTime};" ];
      families = [ family ];
      channel = _: [
        "gateway direct;"
        "import filter ibgp_import;"
        (exportWhere (allOf [ (atom "source = RTS_STATIC") (netIn (announcedOverIbgp family)) ]))
        (if nextHop == null then "next hop self;" else "next hop address ${nextHop};")
        "preference ${toString roles.ibgp.preference};"
      ];
    };

  # Single-hop BFD on the interfaces with iBGP peers
  ibgpBfd = block "protocol bfd ibgp_bfd" (concatMap
    (interface: block' ''interface "${interface}"'' [
      "interval ${toString cfg.ibgp.bfd.interval} ms;"
      "multiplier ${toString cfg.ibgp.bfd.multiplier};"
    ])
    (lib.unique (map (s: s.peer.interface) ibgpSessions)));

  # BMP to a station, such as the `treehouse` looking glass
  bmpProtocol = block "protocol bmp" [
    "station address ip ${cfg.bmp.station.address} port ${toString cfg.bmp.station.port};"
    ''system name "${cfg.bmp.systemName}";''
    ''system description "BIRD on ${cfg.bmp.systemName}";''
    "monitoring rib in pre_policy;"
    "monitoring rib in post_policy;"
    "tx buffer limit ${toString cfg.bmp.txBufferLimit};"
  ];

  # The sessions in the order of their protocols below, as `treehouse` lists them, with the AS-set
  # of those whose routes are checked against IRR
  bmpSessions = mapAttrsToList
    (name: s: { inherit name; inherit (s) neighbor asn; description = description s; }
      // optionalAttrs (irrLists.sessions' ? ${name}) { as_set = s.asSet; })
    sessions
  ++ map
    (s: { name = ibgpName s; neighbor = s.peer.neighbor.${s.family}; inherit (cfg) asn; description = ibgpDescription s; })
    ibgpSessions;

  sections = [
    header
    (optionalLines rpkiEnabled rpkiConfig)
    bogonConfig
    irrLists.includes
  ]
  ++ importFilters
  ++ optional ibgpEnabled ibgpImport
  ++ [ deviceProtocols ]
  ++ map staticProtocol families
  ++ map kernelProtocol families
  ++ optional (ibgpEnabled && cfg.ibgp.bfd.enable) ibgpBfd
  ++ mapAttrsToList sessionProtocol sessions
  ++ map ibgpProtocol ibgpSessions
  ++ optional cfg.bmp.enable bmpProtocol;
in
{
  text = concatMapStringsSep "\n\n" (concatStringsSep "\n") (filter (l: l != [ ]) sections)
    + "\n" + optionalString (cfg.extraConfig != "") "\n${cfg.extraConfig}";
  sessions = bmpSessions;
}
