# Shared pieces of the BGP module: address families, session roles, and helpers for writing BIRD
# config
{ lib }:
let
  inherit (lib)
    any attrNames concatStringsSep filter head length map;
in
rec {
  families = [ "ipv4" "ipv6" ];
  familyOf = addr: if lib.my.isIPv6 addr then "ipv6" else "ipv4";
  short = family: if family == "ipv4" then "4" else "6";
  familyLabels = { ipv4 = "IPv4"; ipv6 = "IPv6"; };

  # Prefixes (attribute names) in a family
  prefixesOf = family: attrs: filter (p: familyOf p == family) (attrNames attrs);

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
    # With our other routers (`my.bgp.ibgp`): below statics (200), above every external session
    ibgp = {
      preference = 150;
      learned = 4;
    };
  };
  # Roles a session in `my.bgp.sessions` can have
  externalRoles = removeAttrs roles [ "ibgp" ];

  # How session names from `neighbors` start, by role
  sessionKinds = { upstream = "upstream"; routeServer = "ixp"; peer = "peer"; };

  # Config is built as lists of lines so nested blocks indent cleanly
  indent = map (l: if l == "" then "" else "  ${l}");
  block = header: body: [ "${header} {" ] ++ indent body ++ [ "}" ];
  # Channel and filter blocks inside a protocol end with `};`
  block' = header: body: [ "${header} {" ] ++ indent body ++ [ "};" ];
  optionalLines = cond: lines: if cond then lines else [ ];

  prefixSet = ps: "[ ${concatStringsSep ", " ps} ]";

  # BIRD filter expressions. Constants fold away, so an empty prefix set (which BIRD rejects)
  # becomes `false` and drops out of the expression it's in, and `render` adds only the
  # parentheses needed.
  expr = rec {
    true' = { op = "const"; value = true; };
    false' = { op = "const"; value = false; };
    atom = text: { op = "atom"; inherit text; };

    isConst = value: e: e.op == "const" && e.value == value;

    not = e: if e.op == "const" then { op = "const"; value = !e.value; } else { op = "not"; inherit e; };

    # `and`/`or` of some terms, dropping the identity and stopping at the absorbing constant
    combine = op: identity: terms:
      let terms' = filter (t: !(isConst identity t)) terms;
      in
      if any (isConst (!identity)) terms' then { op = "const"; value = !identity; }
      else if terms' == [ ] then { op = "const"; value = identity; }
      else if length terms' == 1 then head terms'
      else { inherit op; terms = terms'; };
    allOf = combine "and" true;
    anyOf = combine "or" false;

    # Whether the route is in any of the prefixes, written as a BIRD set
    netIn = ps: if ps == [ ] then false' else atom "net ~ ${prefixSet ps}";
    # Whether the route falls within any of the prefixes; BIRD sets can't mix families
    netWithin = space: anyOf (map
      (family: netIn (map (p: "${p}+") (filter (p: familyOf p == family) space)))
      families);
    hasCommunity = c: atom "bgp_large_community ~ [${c}]";

    render = e:
      let
        # `&&` binds tighter than `||`
        operand = op: t: if t.op == "or" && op == "and" then "(${render t})" else render t;
      in
      if e.op == "const" then (if e.value then "true" else "false")
      else if e.op == "atom" then e.text
      else if e.op == "not" then "!(${render e.e})"
      else concatStringsSep (if e.op == "and" then " && " else " || ") (map (operand e.op) e.terms);

    # `if <cond> then <action>;`, or nothing when the condition can't hold
    ifThen = cond: action:
      if isConst false cond then [ ]
      else if isConst true cond then [ "${action};" ]
      else [ "if ${render cond} then ${action};" ];
    # A channel's export, from what it should send
    exportWhere = cond:
      if isConst false cond then "export none;"
      else if isConst true cond then "export all;"
      else "export where ${render cond};";
  };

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
}
