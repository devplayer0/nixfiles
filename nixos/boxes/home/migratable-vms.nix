# VMs that live-migrate between `palace` and `castle`. Both hosts build them from this one
# definition, so QEMU sees the same machine on each; hosts add only their side of `migration`.
# Everything that reaches the guest comes from `pkgs` (one channel for both hosts) so its store
# paths match too.
{ lib, pkgs }:
let
  inherit (lib) mkMerge;
  inherit (lib.my) vm;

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

  slopCannon = {
    # On `cellar`'s RAID; each host connects it, so untrusted guests never speak NVMe-oF
    disk = rec {
      nqn = "nqn.2016-06.io.spdk:slop-cannon";
      serial = "SPDK00000000000004";
      device = "/dev/disk/by-id/nvme-SPDK_bdev_Controller_${serial}";
    };
    mac = "52:54:00:71:22:ea";
  };
in
{
  inherit slopCannon;

  # Connects a guest's disk on `cellar` (at `address`) as `hostnqn`, giving up on a dead target
  # rather than hanging the host's I/O
  cellarDiskService = { address, hostnqn }: name: disk: {
    description = "Connect ${name}'s NVMe-oF disk";
    path = with pkgs; [ nvme-cli systemd ];
    script = ''
      until nvme connect -t rdma -a ${address} -s 4420 -n ${disk.nqn} -q ${hostnqn} \
        --ctrl-loss-tmo 60; do
        sleep 5
      done
      udevadm wait --timeout 30 ${disk.device}
    '';
    preStop = ''
      nvme disconnect -n ${disk.nqn}
    '';
    # Restarting it takes the VM down with it; a changed connection applies when the VM restarts
    restartIfChanged = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      TimeoutStartSec = "5min";
    };
  };

  instances = {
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
      drives = [
        (mkMerge [
          (vm.blockDisk "disk" slopCannon.disk.device)
          { frontendOpts.bootindex = 0; }
        ])
      ];
      # virtio-net on the `lan-untrusted` bridge rather than a VF, which can't migrate
      networks.untrusted = {
        bridge = "lan-untrusted";
        ifname = "vm-slop-cannon";
        inherit (slopCannon) mac;
        waitOnline = "carrier";
        guard = true;
      };
      migration = {
        enable = true;
        port = 4441;
        multifdChannels = 8;
      };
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
      migration = {
        enable = true;
        port = 4440;
        multifdChannels = 8;
      };
    };
  };
}
