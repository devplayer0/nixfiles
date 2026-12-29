{ lib }: 
let
  inherit (builtins) attrValues concatMap filter;
  inherit (lib) concatStringsSep concatMapStringsSep hasInfix optional unique;
  inherit (lib.my.net) cidr;
in
rec {
  # Apex NS records for each of `nameservers` (fully qualified, without the trailing dot)
  nsRecords = nameservers: concatMapStringsSep "\n" (ns: "@ IN NS ${ns}.") nameservers;

  # Every DNS name in the network inventory (see `names` in `nixos/inventory/default.nix`)
  inventoryNames = inventory: concatMap (h: h.names) (attrValues inventory.hosts);

  # A, AAAA and CNAME records for the inventory's names in `domain`
  fwdRecords = { inventory, domain }:
    concatStringsSep "\n" (unique (concatMap
      (n:
        optional (n.v4 != null) "${n.name} IN A ${n.v4}" ++
        optional (n.v6 != null) "${n.name} IN AAAA ${n.v6}" ++
        map (alt: "${alt} IN CNAME ${n.name}") n.altNames)
      (filter (n: n.domain == domain) (inventoryNames inventory))));

  # PTR records for the inventory's addresses in `prefix`, whichever domain their names are in, for
  # the reverse zone of exactly that prefix
  ptrRecords = { inventory, prefix }:
  let
    isV6 = hasInfix ":" prefix;
    fam = if isV6 then "v6" else "v4";
    # Labels an address has below the zone
    ndots = if isV6 then (128 - cidr.length prefix) / 4 else (32 - cidr.length prefix) / 8;
  in
    concatStringsSep "\n" (unique (map
      (n: "@@PTR:${n.${fam}}:${toString ndots}@@ IN PTR ${n.name}.${n.domain}.")
      (filter
        (n: n.${fam} != null && n.genPTR.${fam} && cidr.contains n.${fam} prefix)
        (inventoryNames inventory))));

  ifaceA = { pkgs, iface, skipBroadcasts ? [] }:
  let
    extraFilters = concatMapStringsSep " " (b: ''and .broadcast != \"${b}\"'') skipBroadcasts;
    script = pkgs.writeText "if-${iface}-a.lua" ''
      local proc = io.popen("${pkgs.iproute2}/bin/ip -j addr show dev ${iface} | ${pkgs.jq}/bin/jq -r '.[0].addr_info[] | select(.family == \"inet\" and .scope == \"global\" ${extraFilters}).local'", "r")
      assert(proc, "failed to popen")

      local addr_line = proc:read("*l")
      assert(proc:close(), "command failed")
      assert(addr_line, "no output from command")

      return addr_line
    '';
  in
    ''A "dofile('${script}')"'';

  lookupIP = { pkgs, hostname, server, type ? "A" }:
  let
    script = pkgs.writeScript "drill-${hostname}-${server}.lua" ''
      local proc = io.popen("${pkgs.ldns}/bin/drill -Q @${server} ${hostname} ${type}", "r")
      assert(proc, "failed to popen")

      local addr_line = proc:read("*l")
      assert(proc:close(), "command failed")
      assert(addr_line, "no output from command")

      return addr_line
    '';
  in
    ''${type} "dofile('${script}')"'';
}
