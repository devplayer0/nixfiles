# IRR prefix lists: one include file per network, fetched by `bird-irr` into its state directory
{ lib, pkgs, cfg, sessions, util }:
let
  inherit (lib) attrNames concatStringsSep filterAttrs mapAttrsToList;
in
rec {
  sessions' = filterAttrs (_: s: s.role != "collector" && s.irr != "off") sessions;
  # AS-sets, by neighbor ASN
  networks = lib.listToAttrs (mapAttrsToList (_: s: lib.nameValuePair (toString s.asn) s.asSet) sessions');
  enabled = networks != { };

  dir = "/var/lib/bird-irr";
  setName = asn: family: "IRR_AS${toString asn}_${util.short family}";
  includes = map (asn: ''include "irr/AS${asn}.conf";'') (attrNames networks);

  # Until a list is fetched, a network's routes match nothing (and are rejected or tagged)
  placeholder = asn:
    "define ${setName asn "ipv4"} = [ 0.0.0.0/32 ];\ndefine ${setName asn "ipv6"} = [ ::/128 ];";
  placeholders = dir: concatStringsSep "\n" (mapAttrsToList
    (asn: _: ''[ -e ${dir}/AS${asn}.conf ] || printf '${placeholder asn}\n' > ${dir}/AS${asn}.conf'')
    networks);

  fetch = pkgs.writeShellApplication {
    name = "bird-irr";
    runtimeInputs = with pkgs; [ bgpq4 cfg.package systemd ];
    text = ''
      exec ${pkgs.python3}/bin/python3 ${./irr.py} \
        ${pkgs.writeText "bird-irr-networks.json" (builtins.toJSON networks)} ${dir} /etc/bird/bird.conf
    '';
  };
}
