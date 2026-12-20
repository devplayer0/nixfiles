# Bridged guest interfaces held to what a NIC enforces for an SR-IOV VF: the guest's own MAC and
# no VLAN tags
{ lib, pkgs, config, ... }:
let
  inherit (builtins) attrValues filter;
  inherit (lib)
    concatMapStringsSep concatStringsSep flatten mapAttrsToList mkIf mkMerge mkOption optional;
  inherit (lib.my) mkBoolOpt';

  cfg = config.my.vms;
  nftables = config.networking.nftables.enable;

  guardedNets = i: filter (net: net.guard && net.bridge != null) (attrValues i.networks);
  guarded = flatten (map guardedNets (attrValues cfg.instances));

  chains =
  let
    rules = concatMapStringsSep "\n  " (net: concatStringsSep "\n  " [
      "iifname \"${net.ifname}\" ether saddr != ${net.mac} drop"
      "iifname \"${net.ifname}\" ether type { 8021q, 8021ad } drop"
    ]) guarded;
  in
  ''
    chain forward {
      type filter hook forward priority filter; policy accept;
      ${rules}
    }
    chain input {
      type filter hook input priority filter; policy accept;
      ${rules}
    }
  '';

  # Without a host ruleset, a service loads the table on its own
  script = pkgs.writeText "vm-guard.nft" ''
    table bridge vm_guard
    delete table bridge vm_guard
    table bridge vm_guard {
      ${chains}
    }
  '';

  netOpts = {
    options.guard = mkBoolOpt' false
      ("Whether the bridge drops frames from the guest that carry VLAN tags or don't come from " +
      "its own MAC, as a NIC does for an SR-IOV VF.");
  };

  vmOpts = with lib.types; {
    options.networks = mkOption {
      type = attrsOf (submoduleWith { modules = [ netOpts ]; });
    };
  };

  needsService = i: !nftables && guardedNets i != [ ];
in
{
  options.my.vms.instances = with lib.types; mkOption {
    type = attrsOf (submodule vmOpts);
  };

  config = mkIf (guarded != [ ]) {
    # Part of the host's nftables ruleset where there is one, so reloading it keeps the guard
    networking.nftables.tables.vm_guard = mkIf nftables {
      family = "bridge";
      content = chains;
    };

    systemd.services = mkMerge ([
      {
        vm-guard = mkIf (!nftables) {
          description = "Guard bridged VM interfaces";
          before = [ "network-pre.target" ];
          wants = [ "network-pre.target" ];
          wantedBy = [ "multi-user.target" ];
          # Replacing the table is atomic; restarting would take the VMs that require it down
          reloadIfChanged = true;

          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = "${pkgs.nftables}/bin/nft -f ${script}";
            ExecReload = "${pkgs.nftables}/bin/nft -f ${script}";
            ExecStop = "${pkgs.nftables}/bin/nft delete table bridge vm_guard";
          };
        };
      }
    ] ++ mapAttrsToList (n: i: {
      "vm@${n}" = mkIf (needsService i) {
        requires = [ "vm-guard.service" ];
        after = [ "vm-guard.service" ];
      };
    }) cfg.instances);
  };
}
