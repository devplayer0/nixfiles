{ lib, pkgs, config, ... }:
let
  inherit (builtins) filter any attrValues readFile replaceStrings toJSON;
  inherit (lib)
    unique optional optionals optionalString flatten concatStringsSep
    concatMapStringsSep mapAttrsToList mapAttrs' filterAttrs nameValuePair mkIf mkMerge
    mkDefault mkOption;
  inherit (lib.my) mkOpt' mkBoolOpt';

  flattenQEMUOpts = attrs:
    concatStringsSep
      ","
      (mapAttrsToList
        (k: v: if (v != null) then "${k}=${toString v}" else k)
        attrs);
  qemuOpts = with lib.types; coercedTo (attrsOf unspecified) flattenQEMUOpts str;
  extraQEMUOpts = o: optionalString (o != "") ",${o}";

  vmctl = pkgs.writers.writePython3Bin "vmctl"
    { libraries = [ pkgs.python3Packages.qemu ]; }
    (replaceStrings
      [ "@socat@" "@iproute2@" ]
      [ "${pkgs.socat}" "${pkgs.iproute2}" ]
      (readFile ./vmctl.py));

  cfg = config.my.vms;
  migratable = filterAttrs (_: i: i.migration.enable) cfg.instances;
  guarded = flatten (map
    (i: filter (net: net.guard && net.bridge != null) (attrValues i.networks))
    (attrValues cfg.instances));
  hostFDBs = i: filter (net: net.hostFDB != null) (attrValues i.networks);
  nftables = config.networking.nftables.enable;
  guardChains =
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
  guardScript = pkgs.writeText "vm-guard.nft" ''
    table bridge vm_guard
    delete table bridge vm_guard
    table bridge vm_guard {
      ${guardChains}
    }
  '';

  netOpts = with lib.types; { name, iName, ... }: {
    options = {
      ifname = mkOpt' str "vm-${iName}" "TAP device to create / use.";
      bridge = mkOpt' (nullOr str) name "Network bridge to connect to (null to not attach to bridge).";
      waitOnline = mkOpt' (either bool str) true
        "Whether to wait for networkd to consider the bridge / existing TAP device online. Pass a string to set the OPERSTATE will wait for.";
      tapFD = mkOpt' (nullOr ints.unsigned) null "FD to use to pass existing TAP device.";

      model = mkOpt' str "virtio-net" "Device type for network interface.";
      mac = mkOpt' str null "Guest MAC address.";
      hostFDB = mkOpt' (nullOr str) null
        ("Device to give the guest's MAC as a static FDB entry (`self`) while the guest runs on " +
        "this host. A NIC's embedded switch otherwise keeps frames from its SR-IOV VFs to that " +
        "MAC off the PF, where the bridge is.");
      guard = mkBoolOpt' false
        ("Whether the bridge drops frames from the guest that carry VLAN tags or don't come from " +
        "its own MAC, as a NIC does for an SR-IOV VF.");
      extraOptions = mkOpt' qemuOpts { } "Extra QEMU options to set for the NIC.";
    };
  };

  driveOpts = with lib.types; {
    options = {
      name = mkOpt' str null "Drive name.";
      backend = mkOpt' qemuOpts { } "Backend blockdev options.";

      format = mkOpt' qemuOpts { } "Format blockdev options.";
      formatBackendProp = mkOpt' str "file" "Property that references the backend blockdev.";

      frontend = mkOpt' str "virtio-blk" "Frontend device driver.";
      frontendOpts = mkOpt' qemuOpts { } "Frontend device options.";
    };
  };

  hostDevOpts = with lib.types; {
    options = {
      index = mkOpt' ints.unsigned null "Index of device in guest (for root port chassis and slot).";
      hostBDF = mkOpt' str null "PCI BDF of host device.";
      bindVFIO = mkBoolOpt' true "Whether to automatically bind the device to vfio-pci.";
      extraOptions = mkOpt' qemuOpts { } "Extra QEMU options for the vfio-pci QEMU device.";
    };
  };

  vmOpts = with lib.types; { name, ... }: {
    options = {
      qemuBin = mkOpt' path "${pkgs.qemu_kvm}/bin/qemu-kvm" "Path to QEMU executable.";
      qemuFlags = mkOpt' (listOf str) [ ] "Additional flags to pass to QEMU.";
      autoStart = mkBoolOpt' true "Whether to start the VM automatically at boot.";
      migration = {
        enable = mkBoolOpt' false
          ("Whether the VM can live-migrate between this host and a peer with the same VM " +
          "definition. Whichever host isn't running it may wait for it in QEMU's incoming mode; " +
          "`vmctl migrate <vm>` pushes the running guest there.");
        home = mkBoolOpt' true
          ("Whether this is the VM's home, the only host that boots it afresh. Elsewhere it only " +
          "arrives by migration, and stopping it there migrates it home.");
        address = mkOpt' str null "Local address to listen on for incoming migrations.";
        peer = mkOpt' str null "Address of the peer host's migration listener.";
        port = mkOpt' port null "TCP port for migrations, the same on both hosts.";
        multifdChannels = mkOpt' (nullOr ints.positive) null
          ("Number of parallel TCP connections for migrations (QEMU's multifd), the same on " +
          "both hosts; null for a single one.");
      };
      cleanShutdown = {
        enabled = mkBoolOpt' true "Whether to attempt to cleanly shut down the guest.";
        timeout = mkOpt' ints.unsigned 30 "Clean shutdown timeout (in seconds).";
      };

      uuid = mkOpt' str null "QEMU machine UUID.";
      machine = mkOpt' str "q35" "QEMU machine type.";
      enableKVM = mkBoolOpt' true "Whether to enable KVM.";
      enableUEFI = mkBoolOpt' true "Whether to enable UEFI.";
      ovmfPackage = mkOpt' package cfg.ovmfPackage
        "OVMF package; migratable VMs need the same one on both hosts.";
      cpu = mkOpt' str "host" "QEMU CPU model.";
      smp = {
        cpus = mkOpt' ints.unsigned 1 "Number of CPU cores.";
        threads = mkOpt' ints.unsigned 1 "Number of threads per core.";
      };
      memory = mkOpt' ints.unsigned 1024 "Amount of RAM (mebibytes).";
      boot = mkOpt' qemuOpts { menu = "on"; splash-time = 5000; } "Boot options.";
      vga = mkOpt' str "virtio" "VGA card type.";
      spice.enable = mkBoolOpt' true "Whether to enable SPICE.";
      networks = mkOption {
        description = "Networks to attach VM to.";
        type = attrsOf (submoduleWith {
          modules = [ { _module.args.iName = name; } netOpts ];
        });
        default = { };
      };
      drives = mkOpt' (listOf (submodule driveOpts)) [ ] "Drives to attach to VM.";
      hostDevices = mkOpt' (attrsOf (submodule hostDevOpts)) { } "Host PCI devices to pass to the VM.";
    };
  };

  allHostDevs =
    flatten
      (map
        (i: mapAttrsToList (name: c: c // { inherit name; }) i.hostDevices)
        (attrValues cfg.instances));
  anyVfioDevs = any (d: d.bindVFIO);
  vfioHostDevs = filter (d: d.bindVFIO);

  mkQemuScript = n: i:
  let
    flags =
      i.qemuFlags ++
      [
        "name ${n}"
        "uuid ${i.uuid}"
        "machine ${i.machine}"
        "cpu ${i.cpu}"
        "smp cores=${toString i.smp.cpus},threads=${toString i.smp.threads}"
        "m ${toString i.memory}"
        "boot ${toString i.boot}"
        "nographic"
        "vga ${i.vga}"
        "chardev socket,id=monitor-qmp,path=/run/vms/${n}/monitor-qmp.sock,server=on,wait=off"
        "object monitor-qmp,id=mon-qmp,chardev=monitor-qmp"
        "chardev socket,id=monitor,path=/run/vms/${n}/monitor.sock,server=on,wait=off"
        "object monitor-hmp,id=mon-hmp,chardev=monitor"
        "chardev socket,id=tty,path=/run/vms/${n}/tty.sock,server=on,wait=off"
        "device isa-serial,chardev=tty"
      ] ++
      (optional i.enableKVM "enable-kvm") ++
      (optionals i.enableUEFI [
        "drive if=pflash,format=raw,unit=0,readonly=on,file=${i.ovmfPackage.fd}/FV/OVMF_CODE.fd"
        "drive if=pflash,format=raw,unit=1,file=/var/lib/vms/${n}/ovmf_vars.bin"
      ]) ++
      (optional i.spice.enable "spice unix=on,addr=/run/vms/${n}/spice.sock,disable-ticketing=on") ++
      (flatten (mapAttrsToList (nn: c: [
        ("netdev tap,id=${nn}," + (
          if (c.tapFD != null)
            then "fd=${toString c.tapFD} ${toString c.tapFD}<>/dev/tap$(cat /sys/class/net/${c.ifname}/ifindex)"
            else "ifname=${c.ifname},script=no,downscript=no"))
        ("device ${c.model},netdev=${nn},mac=${c.mac}" + (extraQEMUOpts c.extraOptions))
      ]) i.networks)) ++
      (optional (i.networks == { }) "nic none") ++
      (flatten (map (d: [
        "blockdev node-name=${d.name}-backend,${d.backend}"
        "blockdev node-name=${d.name}-format,${d.formatBackendProp}=${d.name}-backend,${d.format}"
        ("device ${d.frontend},id=${d.name},drive=${d.name}-format" + (extraQEMUOpts d.frontendOpts))
      ]) i.drives)) ++
      (flatten (mapAttrsToList (id: c: [
        "device pcie-root-port,id=${id}-port,chassis=${toString c.index},port=${toString c.index}"
        ("device vfio-pci,bus=${id}-port,host=${c.hostBDF}" + (extraQEMUOpts c.extraOptions))
      ]) i.hostDevices));
    args = map (v: "-${v}") flags;
  in
  ''
    ${optionalString i.migration.enable ''
      # Wait for the guest to migrate in, unless this is its home and it isn't away; `vmctl listen`
      # sets up the migration and starts listening once QEMU is up
      incoming=()
      if ${if i.migration.home then ''[ -e "$STATE_DIRECTORY"/away ]'' else "true"}; then
        incoming=(-incoming defer)
      fi
    ''}
    exec ${i.qemuBin} \
      ${concatStringsSep " \\\n  " args}${optionalString i.migration.enable " \"\${incoming[@]}\""}
  '';
in
{
  options.my.vms = with lib.types; {
    instances = mkOpt' (attrsOf (submodule vmOpts)) { } "VM instances.";
    ovmfPackage = mkOpt' package pkgs.OVMF "Default OVMF package for VMs.";
  };

  config = mkIf (cfg.instances != { }) {
    assertions = [
      {
        assertion = let bdfs = map (d: d.hostBDF) allHostDevs; in (unique bdfs) == bdfs;
        message = "VMs cannot share host devices!";
      }
    ];

    environment = {
      systemPackages = [ vmctl ];

      # Read by `vmctl`
      etc = mapAttrs' (n: i: nameValuePair "vms/${n}.json" {
        text = toJSON {
          qmp = "/run/vms/${n}/monitor-qmp.sock";
          monitor = "/run/vms/${n}/monitor.sock";
          tty = "/run/vms/${n}/tty.sock";
          state = "/var/lib/vms/${n}";
          shutdownTimeout = if i.cleanShutdown.enabled then i.cleanShutdown.timeout else null;
          inherit (i.migration) home;
          migration =
            if i.migration.enable
            then { inherit (i.migration) address peer port multifdChannels; }
            else null;
          fdb = map (net: { dev = net.hostFDB; inherit (net) mac; }) (hostFDBs i);
        };
      }) cfg.instances;
    };

    # Incoming migrations come from the peer
    my.firewall.extraRules = concatStringsSep "\n" (mapAttrsToList (n: i: ''
      table inet filter {
        chain input {
          ip saddr ${i.migration.peer} tcp dport ${toString i.migration.port} accept
        }
      }
    '') migratable);

    # Part of the host's nftables ruleset where there is one, so reloading it keeps the guard
    networking.nftables.tables.vm_guard = mkIf (guarded != [ ] && nftables) {
      family = "bridge";
      content = guardChains;
    };

    services.udev = {
      packages =
        optionals
          (anyVfioDevs allHostDevs)
          [
            pkgs.vfio-pci-bind
            (pkgs.writeTextDir
              "etc/udev/rules.d/20-vfio-tags.rules"
              (concatMapStringsSep
                "\n"
                (d: ''ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:${d.hostBDF}", TAG="vfio-pci-bind"'')
                (vfioHostDevs allHostDevs)))
          ];
    };

    my.tmproot.persistence.config.directories = [ "/var/lib/vms" ];

    systemd = mkMerge ([ ] ++
      (mapAttrsToList (n: i: {
        # TODO: LLDP?
        network.networks =
          mapAttrs'
            (nn: net: {
              name = "70-vm-${n}-${nn}";
              value = {
                matchConfig = {
                  Name = net.ifname;
                  Kind = "tun";
                };
                networkConfig.Bridge = net.bridge;
              };
            })
            (filterAttrs (_: net: net.bridge != null) i.networks);
        services."vm@${n}" =
        let
          guard = optional
            (!nftables && any (net: net.guard && net.bridge != null) (attrValues i.networks))
            "vm-guard.service";
          dependencies =
            map
              (net:
              let
                ifname = if net.bridge != null then net.bridge else net.ifname;
                arg = if net.waitOnline == true then ifname else "${ifname}:${net.waitOnline}";
              in
              "systemd-networkd-wait-online@${arg}.service")
              (filter (net: (net.bridge != null || net.tapFD != null) && net.waitOnline != false) (attrValues i.networks));
        in
        {
          description = "Virtual machine '${n}'";
          # Use `Wants=` instead of `Requires=`. Otherwise restarting the wait-online services will cause the VM to
          # restart as well.
          wants = dependencies ++ optional i.migration.enable "network-online.target";
          requires = guard;
          # Migrations need the network up, including while stopping at shutdown
          after = dependencies ++ guard ++ optional i.migration.enable "network-online.target";
          # Away from home, suspending stops the VM first, which migrates it home
          conflicts = optional (i.migration.enable && !i.migration.home) "sleep.target";
          before = optional (i.migration.enable && !i.migration.home) "sleep.target";
          serviceConfig = {
            ExecStop = mkIf (i.cleanShutdown.enabled || i.migration.enable) "${vmctl}/bin/vmctl stop ${n}";
            # `vmctl stop` quits QEMU itself once the guest's shutdown times out; away from home,
            # stopping migrates the guest home first
            TimeoutStopSec = i.cleanShutdown.timeout + 10 +
              (if i.migration.enable && !i.migration.home then 300 else 0);

            RuntimeDirectory = "vms/${n}";
            StateDirectory = "vms/${n}";
          };

          preStart =
          let
            hostDevs = attrValues i.hostDevices;
          in
            ''
              if [ ! -e "$STATE_DIRECTORY"/ovmf_vars.bin ]; then
                cp "${i.ovmfPackage.fd}"/FV/OVMF_VARS.fd "$STATE_DIRECTORY"/ovmf_vars.bin
              fi

              ${optionalString (anyVfioDevs hostDevs) ''
                iommu_group() {
                  g=/sys/bus/pci/devices/0000:$1/iommu_group
                  until [ -e $g ]; do
                    sleep 0.1
                  done
                  basename $(readlink $g)
                }
                wait_vfio() {
                  until [ -e /dev/vfio/$(iommu_group $1) ]; do
                    sleep 0.1
                  done
                }

                ${concatMapStringsSep "\n" (d: "wait_vfio ${d.hostBDF}") (vfioHostDevs hostDevs) }
              ''}
            '';
          script = mkQemuScript n i;
          postStart =
            ''
              socks=(monitor-qmp monitor tty${optionalString i.spice.enable " spice"})
              for s in ''${socks[@]}; do
                path="$RUNTIME_DIRECTORY"/''${s}.sock
                until [ -e "$path" ]; do sleep 0.1; done
                chgrp kvm "$path"
                chmod 770 "$path"
              done
              ${optionalString i.migration.enable "${vmctl}/bin/vmctl listen ${n}"}
            '';
          restartIfChanged = mkDefault false;
          wantedBy = optional i.autoStart "machines.target";
        };

        # Away from home, the VM stopped before suspending; wait for the guest again on resume.
        # Starting `vm@` directly from the sleep transaction would conflict with stopping it.
        services."vm-resume-${n}" =
        let
          targets = [ "suspend.target" "hibernate.target" "hybrid-sleep.target" "suspend-then-hibernate.target" ];
        in
        mkIf (i.migration.enable && !i.migration.home && i.autoStart) {
          description = "Restart VM '${n}' after resuming";
          after = targets;
          wantedBy = targets;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = "${config.systemd.package}/bin/systemctl start --no-block vm@${n}.service";
          };
        };

        # Once the guest runs here, clears the away marker (at home) and adds its FDB entries; those
        # go when the VM stops or restarts into standby
        services."vm-arrival-${n}" = mkIf ((i.migration.enable && i.migration.home) || hostFDBs i != [ ]) {
          description = "Note when VM '${n}' runs here";
          after = [ "vm@${n}.service" ];
          bindsTo = [ "vm@${n}.service" ];
          wantedBy = [ "vm@${n}.service" ];
          serviceConfig = {
            RemainAfterExit = true;
            ExecStart = "${vmctl}/bin/vmctl await-arrival ${n}";
            ExecStop = map
              (net: "-${pkgs.iproute2}/bin/bridge fdb del ${net.mac} dev ${net.hostFDB} self")
              (hostFDBs i);
          };
        };
      }) cfg.instances) ++
      [
        (mkIf (guarded != [ ] && !nftables) {
          services.vm-guard = {
            description = "Guard bridged VM interfaces";
            before = [ "network-pre.target" ];
            wants = [ "network-pre.target" ];
            wantedBy = [ "multi-user.target" ];
            # Replacing the table is atomic; restarting would take the VMs that require it down
            reloadIfChanged = true;
            serviceConfig = {
              Type = "oneshot";
              RemainAfterExit = true;
              ExecStart = "${pkgs.nftables}/bin/nft -f ${guardScript}";
              ExecReload = "${pkgs.nftables}/bin/nft -f ${guardScript}";
              ExecStop = "${pkgs.nftables}/bin/nft delete table bridge vm_guard";
            };
          };
        })
      ]);
  };
}
