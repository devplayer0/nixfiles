# VMs that live-migrate between `palace` (their home) and `castle`. Both import this module, so
# QEMU sees the same machine on each; `my.vms` works out each host's side of the migration.
# Everything that reaches the guest comes from one channel so its store paths match too.
{ lib, pkgs', config, allAssignments, ... }:
let
  inherit (lib) mkIf;
  inherit (lib.my) vm;

  pkgs = pkgs'.mine;

  migration = port: {
    enable = true;
    hosts = [ "palace" "castle" ];
    inherit port;
    multifdChannels = 8;
  };

  # Common to both hosts' CPUs (`palace` is Zen 1, `castle` Zen 4)
  cpu = "EPYC-v4,-xsaves,+svm,+topoext";
  machine = "pc-q35-11.1";

  # Fills most of the test guest's RAM and keeps dirtying part of it, like a busy guest
  testInit = pkgs.writeScript "migrate-test-init" ''
    #!${pkgs.busybox}/bin/sh
    export PATH=${pkgs.busybox}/bin

    mkdir -p /proc /sys /dev /mnt
    mount -t proc proc /proc
    mount -t sysfs sys /sys
    mount -t devtmpfs dev /dev
    mount -t tmpfs -o size=3400m tmpfs /mnt

    echo "migrate-test: filling 3 GiB"
    dd if=/dev/urandom of=/mnt/fill bs=1M count=3072 2>/dev/null

    echo "migrate-test: dirtying 64 MiB/s"
    while :; do
      dd if=/dev/urandom of=/mnt/fill bs=1M count=64 conv=notrunc 2>/dev/null \
        seek=$(( $(od -An -N2 -tu2 /dev/urandom) % 3000 ))
      sleep 1
    done &

    exec setsid cttyhack sh
  '';
  testInitrd = pkgs.makeInitrd {
    contents = [ { object = testInit; symlink = "/init"; } ];
  };

  slopCannonSerial = "SPDK00000000000004";
in
{
  # The guests' disks are LVM PVs; never activate their volume groups away from home (`palace`
  # ignores all NVMe devices)
  environment.etc."lvm/lvm.conf" = mkIf (config.system.name != "palace") {
    text = ''
      devices/global_filter = [ "r|${slopCannonSerial}|" ]
    '';
  };

  # Coding agents yield to storage, the router and the desktop
  systemd.services."vm@slop-cannon".serviceConfig.CPUWeight = 20;

  # Lets each host ask the other for a guest (`vmctl pull`)
  my.vms.requestPort = 4450;

  my.vms.instances = {
    slop-cannon = {
      uuid = "9de7dc84-7506-445f-8e37-37c4cc6d8ed5";
      qemuBin = "${pkgs.qemu_kvm}/bin/qemu-kvm";
      ovmfPackage = pkgs.OVMF;
      inherit cpu machine;
      # Overcommitted so agents can burst; `vm@slop-cannon` has a low CPU weight
      smp = {
        cpus = 16;
        threads = 2;
      };
      memory = 24576;
      cleanShutdown.timeout = 120;

      # On `cellar`'s RAID; each host connects it, so untrusted guests never speak NVMe-oF
      drives = [
        (vm.nvmeOFDisk "disk" {
          nqn = "nqn.2016-06.io.spdk:slop-cannon";
          address = allAssignments.cellar.hi.ipv4.address;
          device = "/dev/disk/by-id/nvme-SPDK_bdev_Controller_${slopCannonSerial}";
        } // { frontendOpts.bootindex = 0; })
      ];

      # virtio-net on the `lan-untrusted` bridge rather than a VF, which can't migrate
      networks.untrusted = {
        bridge = "lan-untrusted";
        ifname = "vm-slop-cannon";
        mac = "52:54:00:71:22:ea";
        waitOnline = "carrier";
        guard = true;
      };

      migration = migration 4441 // { preferAway = true; };
    };

    # Disposable guest for exercising and timing migrations
    migrate-test = {
      uuid = "6f1f8a43-3a0e-4d2b-9f0c-2d1c5b7e8a61";
      qemuBin = "${pkgs.qemu_kvm}/bin/qemu-kvm";
      inherit cpu machine;
      smp = {
        cpus = 2;
        threads = 1;
      };
      memory = 4096;
      enableUEFI = false;
      vga = "none";
      spice.enable = false;
      autoStart = false;
      # The guest ignores ACPI power buttons
      cleanShutdown.timeout = 5;
      qemuFlags = [
        "kernel ${pkgs.linuxPackages.kernel}/bzImage"
        "initrd ${testInitrd}/initrd"
        "append 'console=ttyS0 quiet'"
      ];

      migration = migration 4440;
    };
  };
}
