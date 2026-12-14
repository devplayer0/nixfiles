# Our routing policy for the RIPE Database: per neighbor network, the group it's listed under and an
# import filter per family. Upstream sessions accept anything, others the neighbor's AS-set.
{ lib, sessions, util }:
let
  inherit (lib) concatMap concatMapStringsSep filter filterAttrs head optional splitString;

  rank = [ "upstream" "routeServer" "peer" ];
  importOf = s:
    if s.role == "upstream" then "ANY"
    else if s.asSet == null then "AS${toString s.asn}"
    # RPSL filters name the set without its registry
    else concatMapStringsSep " OR " (set: lib.last (splitString "::" set))
      (filter (set: set != "") (splitString " " s.asSet));
in
lib.mapAttrs
  (asn: ss:
    let
      ranked = lib.sortOn (s: lib.lists.findFirstIndex (r: r == s.role) 0 rank) ss;
      main = head ranked;
    in
    {
      asn = lib.toInt asn;
      name = main.network;
      group = main.role;
      imports = lib.listToAttrs (concatMap
        (family:
          let carrying = filter (s: builtins.elem family s.families) ranked;
          in optional (carrying != [ ]) (lib.nameValuePair family (importOf (head carrying))))
        util.families);
    })
  (lib.groupBy (s: toString (if s.publicAsn != null then s.publicAsn else s.asn))
    (lib.attrValues (filterAttrs (_: s: s.role != "collector") sessions)))
