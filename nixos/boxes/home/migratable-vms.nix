# VMs that live-migrate between `palace` and `castle`. Both hosts build them from this one
# definition, so QEMU sees the same machine on each; hosts add only their side of `migration`.
# Everything that reaches the guest comes from `pkgs` (one channel for both hosts) so its store
# paths match too.
{ lib, pkgs }:
let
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
in
{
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
    };
  };
}
