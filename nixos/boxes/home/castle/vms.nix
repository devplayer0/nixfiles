{
  nixos.systems.castle.configuration = { lib, ... }:
  let
    inherit (lib.my) mkVLAN;
    inherit (lib.my.c) networkd;
    inherit (lib.my.c.home) vlans prefixes;
  in
  {
    # Guests that live on `palace` and visit while `castle` is up; they only arrive by migration
    imports = [ ../migratable-vms.nix ];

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
    };
  };
}
