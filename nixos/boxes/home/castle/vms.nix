{
  nixos.systems.castle.configuration = { lib, pkgs', config, allAssignments, ... }:
  let
    inherit (lib) mapAttrs mkMerge;
    inherit (lib.my) mkVLAN;
    inherit (lib.my.c) networkd;
    inherit (lib.my.c.home) vlans prefixes;

    migratable = import ../migratable-vms.nix { inherit lib; pkgs = pkgs'.mine; };
    inherit (migratable) slopCannon;

    # Suspending tears down the ConnectX's RDMA device, and with it any NVMe/RDMA connection
    sleepConflict = {
      conflicts = [ "sleep.target" ];
      before = [ "sleep.target" ];
    };
  in
  {
    # Guests that live on `palace` and visit while `castle` is up; they only arrive by migration
    my.vms.instances = mapAttrs
      (_: i: mkMerge [
        i
        {
          migration = {
            home = false;
            address = allAssignments.castle.hi.ipv4.address;
            peer = allAssignments.palace.hi.ipv4.address;
          };
        }
      ])
      migratable.instances;

    # Their disks are LVM PVs; never activate the guests' volume groups here
    environment.etc."lvm/lvm.conf".text = ''
      devices/global_filter = [ "r|${slopCannon.disk.serial}|" ]
    '';

    systemd = {
      network = {
        netdevs = mkVLAN "lan-ut-phy" vlans.untrusted // {
          "25-lan-untrusted".netdevConfig = {
            Name = "lan-untrusted";
            Kind = "bridge";
            MTUBytes = toString prefixes.untrusted.mtu;
          };
        };
        networks = {
          "30-et100g".vlan = [ "lan-ut-phy" ];
          # The box itself has no address on `untrusted`; only guests do
          "45-lan-ut-phy" = {
            matchConfig.Name = "lan-ut-phy";
            linkConfig.MTUBytes = toString prefixes.untrusted.mtu;
            networkConfig = networkd.noL3 // {
              Bridge = "lan-untrusted";
            };
          };
          "45-lan-untrusted" = {
            matchConfig.Name = "lan-untrusted";
            linkConfig.RequiredForOnline = "carrier";
            networkConfig = networkd.noL3;
          };
        };
      };

      services = {
        slop-cannon-disk = mkMerge [
          (migratable.cellarDiskService {
            address = allAssignments.cellar.hi.ipv4.address;
            hostnqn = "nqn.2014-08.org.nvmexpress:uuid:${config.my.nvme.uuid}";
          } "slop-cannon" slopCannon.disk)
          sleepConflict
        ];
        "vm@slop-cannon" = {
          requires = [ "slop-cannon-disk.service" ];
          bindsTo = [ "slop-cannon-disk.service" ];
          after = [ "slop-cannon-disk.service" ];
          # Coding agents yield to the desktop
          serviceConfig.CPUWeight = 20;
        };
      };
    };
  };
}
