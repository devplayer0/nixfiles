{ lib, pkgs, config, ... }:
let
  inherit (lib)
    attrNames concatLists concatMap concatMapStringsSep concatStringsSep filter filterAttrs
    genAttrs head length literalMD mapAttrsToList mkIf mkMerge mkOption optional optionalString
    splitString;
  inherit (lib.my) mkOpt' mkBoolOpt' nullOrOpt';

  cfg = config.my.bgp;

  families = [ "ipv4" "ipv6" ];
  familyOf = addr: if lib.my.isIPv6 addr then "ipv6" else "ipv4";
  short = family: if family == "ipv4" then "4" else "6";

  # Import policy and preference for each session role
  roles = {
    upstream = { preference = 100; };
    peer = { preference = 120; };
    routeServer = { preference = 110; };
    # Monitoring sessions (e.g. bgp.tools): we send everything and accept nothing
    collector = { };
  };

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
      install = mkBoolOpt' false "Whether to install the route into the kernel's routing table.";
    };
  };

  sessionOpts = with lib.types; { name, config, ... }: {
    options = {
      enable = mkBoolOpt' true "Whether to enable this session.";
      label = mkOpt' str name ''
        Who the session is with, e.g. `LUJE.net`. The BIRD description adds the IXP and, for a
        single-family session, the address family.
      '';
      ixp = nullOrOpt' str "IXP the session runs over, if any.";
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
      extraConfig = mkOpt' lines "" "Extra BIRD config for the protocol.";
    };
  };

  enabledSessions = filterAttrs (_: s: s.enable) cfg.sessions;

  prefixesOf = family: attrs: filter (p: familyOf p == family) (attrNames attrs);
  prefixSet = ps: "[ ${concatStringsSep ", " ps} ]";

  ownSet = family: prefixSet (prefixesOf family cfg.prefixes);

  announcedTo = name: family: prefixesOf family (filterAttrs
    (_: p: p.announce && (p.announceTo == null || builtins.elem name p.announceTo))
    cfg.prefixes);

  rpkiEnabled = cfg.rpki.validators != { };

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
        if s.interface != null then ''route ${prefix} via "${s.interface}";''
        else "route ${prefix} via ${s.gateway};";
    in
    block "protocol static static${short family}" (
      mapAttrsToList route statics
      ++ block' family [ "import all;" "export none;" ]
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
      announced = announcedTo name family;
      preference = if s.preference != null then s.preference else roles.${s.role}.preference;
    in
    block' family (if s.role == "collector" then [
      "import none;"
      "export all;"
      "add paths tx;"
    ] else [
      "import keep filtered;"
    ] ++ optionalLines rpkiEnabled [
      "# Keeps received routes so ROA changes re-run the import filter"
      "import table on;"
    ] ++ [
      "import filter bgp_import;"
      (if announced == [ ] then "export none;" else "export where net ~ ${prefixSet announced};")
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

  sections = [
    [ ''router id from "${cfg.routerIdFrom}";'' ]
    (optionalLines rpkiEnabled rpkiConfig)
    (block "filter bgp_import" (
      [ "if net ~ ${ownSet "ipv4"} || net ~ ${ownSet "ipv6"} then reject;" ]
      ++ optionalLines rpkiEnabled [ "if rpki_invalid() then reject;" ]
      ++ [ "accept;" ]
    ))
    ([ "protocol device {}" ] ++ block "protocol direct" [
      "interface ${concatMapStringsSep ", " (i: ''"${i}"'') cfg.directInterfaces};"
      "ipv4;"
      "ipv6;"
    ])
  ]
  ++ map staticProtocol families
  ++ map kernelProtocol families
  ++ mapAttrsToList sessionProtocol enabledSessions;

  birdConfig = concatMapStringsSep "\n\n" (concatStringsSep "\n") (filter (l: l != [ ]) sections)
    + "\n" + optionalString (cfg.extraConfig != "") "\n${cfg.extraConfig}";

  passwordSessions = filterAttrs (_: s: s.passwordFile != null) enabledSessions;
  dummyPasswords = concatStringsSep "\n"
    (mapAttrsToList (name: _: "echo '\"dummy\"' > ${name}-password.conf") passwordSessions);

  # Generated config must parse with both BIRD 2 and BIRD 3
  checkWith = bird: pkgs.runCommand "bird-config-check-${bird.name}" { } ''
    cp ${config.environment.etc."bird/bird.conf".source} bird.conf
    ${dummyPasswords}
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
    allowLocalAs = mkBoolOpt' false ''
      Whether to accept routes with our own AS in the path from external sessions (they're still
      rejected for our own prefixes).
    '';

    prefixes = mkOpt' (attrsOf (submodule prefixOpts)) { } ''
      Our own prefixes, by CIDR. They're never accepted from outside; ones with `announce` go out
      to external sessions, exactly as listed, when there's a route for them.
    '';
    statics = mkOpt' (attrsOf (submodule staticOpts)) { } "Static routes, by CIDR.";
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

    sessions = mkOpt' (attrsOf (submodule sessionOpts)) { } "BGP sessions, by BIRD protocol name.";
    extraConfig = mkOpt' lines "" "Extra BIRD config.";
  };

  config = mkIf cfg.enable {
    assertions = mapAttrsToList
      (prefix: s: {
        assertion = (s.interface == null) != (s.gateway == null);
        message = "my.bgp.statics.\"${prefix}\" needs exactly one of `interface` and `gateway`";
      })
      cfg.statics;

    environment.etc = mkMerge (mapAttrsToList
      (name: s: { "bird/${name}-password.conf".source = s.passwordFile; })
      passwordSessions);

    services.bird = {
      enable = true;
      inherit (cfg) package;
      preCheckConfig = dummyPasswords;
      config = birdConfig;
    };

    system.checks = map checkWith [ pkgs.bird2 pkgs.bird3 ];
  };
}
