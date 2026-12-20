{
  nixos.systems.castle.configuration = { lib, pkgs', allAssignments, ... }:
  let
    inherit (lib) mkMerge;

    migratable = import ../migratable-vms.nix { inherit lib; pkgs = pkgs'.mine; };
  in
  {
    # Guests that live on `palace` and visit while `castle` is up; they only arrive by migration
    my.vms.instances.migrate-test = mkMerge [
      migratable.migrate-test
      {
        migration = {
          home = false;
          address = allAssignments.castle.hi.ipv4.address;
          peer = allAssignments.palace.hi.ipv4.address;
        };
      }
    ];
  };
}
