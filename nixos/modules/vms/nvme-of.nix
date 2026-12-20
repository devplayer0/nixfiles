# Drives backed by NVMe-oF namespaces, which the host connects for the VM
{ lib, pkgs, config, ... }:
let
  inherit (builtins) any attrValues filter listToAttrs;
  inherit (lib) mapAttrsToList mkIf mkMerge mkOption nameValuePair optional;
  inherit (lib.my) mkOpt';

  cfg = config.my.vms;
  hostNQN = "nqn.2014-08.org.nvmexpress:uuid:${config.my.nvme.uuid}";

  nvmeOFDrives = i: filter (d: d.nvmeOF != null) i.drives;
  diskUnit = n: d: "${n}-${d.name}.service";

  nvmeOFOpts = with lib.types; {
    options = {
      nqn = mkOpt' str null "Subsystem NQN.";
      address = mkOpt' str null "Target address.";
      port = mkOpt' port 4420 "Target port.";
      transport = mkOpt' (enum [ "rdma" "tcp" ]) "rdma" "NVMe-oF transport.";
      device = mkOpt' str null "Block device the namespace appears as, e.g. under `/dev/disk/by-id`.";
    };
  };

  driveOpts = with lib.types; {
    options.nvmeOF = mkOpt' (nullOr (submodule nvmeOFOpts)) null
      ("NVMe-oF namespace backing the drive. The host connects it as `<vm>-<drive>.service`, " +
      "which the VM binds to, using `my.nvme.uuid` as its host ID.");
  };

  vmOpts = with lib.types; {
    options.drives = mkOption {
      type = listOf (submodule driveOpts);
    };
  };

  # Gives up on a dead target rather than hanging the host's I/O
  mkDiskService = n: d: with d.nvmeOF; {
    description = "Connect NVMe-oF drive '${d.name}' of VM '${n}'";
    path = [ pkgs.nvme-cli config.systemd.package ];
    # Restarting it takes the VM down with it; a changed connection applies when the VM restarts
    restartIfChanged = false;
    # An RDMA connection doesn't survive suspend; disconnect first, which stops the VM
    conflicts = optional (transport == "rdma") "sleep.target";
    before = optional (transport == "rdma") "sleep.target";

    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "5min";
    };

    script = ''
      until nvme connect -t ${transport} -a ${address} -s ${toString port} -n ${nqn} \
        -q ${hostNQN} --ctrl-loss-tmo 60; do
        sleep 5
      done
      udevadm wait --timeout 30 ${device}
    '';

    preStop = "nvme disconnect -n ${nqn}";
  };

  # The VM goes when its disks do
  mkVMService = n: i:
  let
    disks = map (diskUnit n) (nvmeOFDrives i);
  in
  {
    requires = disks;
    bindsTo = disks;
    after = disks;
  };
in
{
  options.my.vms.instances = with lib.types; mkOption {
    type = attrsOf (submodule vmOpts);
  };

  config = mkIf (cfg.instances != { }) {
    assertions = [
      {
        assertion = any (i: nvmeOFDrives i != [ ]) (attrValues cfg.instances) -> config.my.nvme.uuid != null;
        message = "VMs with NVMe-oF drives need `my.nvme.uuid` for the host NQN";
      }
    ];

    systemd.services = mkMerge (mapAttrsToList (n: i:
      { "vm@${n}" = mkVMService n i; } //
      listToAttrs (map (d: nameValuePair "${n}-${d.name}" (mkDiskService n d)) (nvmeOFDrives i))
    ) cfg.instances);
  };
}
