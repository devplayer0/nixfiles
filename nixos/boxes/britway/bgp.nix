{ lib, pkgs, config, assignments, allAssignments, ... }:
let
  inherit (lib.my.c.britway) assignedV6;
  inherit (lib.my.c.as211024.aggregates) v6;
  inherit (lib.my.bgp) upstream;

  vultrPassword = config.age.secrets."britway/bgp-password-vultr.conf".path;
  vultr = {
    multihop = 2;
    passwordFile = vultrPassword;
    # Vultr's private ASNs start every path
    stripAsns = [ 64515 65534 ];
    network = "Vultr";
    publicAsn = 20473;
  };
in
{
  config = {
    my = {
      secrets.files."britway/bgp-password-vultr.conf" = {
        owner = "bird";
        group = "bird";
      };

      bgp = {
        enable = true;
        package = pkgs.bird2;
        routerIdFrom = "veth0";
        site = lib.my.c.as211024.bgpSites.britway;
        # So we can see routes we announce from other routers
        allowLocalAs = true;

        prefixes = {
          "${assignments.vultr.ipv4.address}/32".announce = false;
          ${v6.internal} = { };
          ${v6.colony} = { };
          ${v6.home} = { };
        };
        statics = lib.my.bgp.meshStatics // lib.my.bgp.routerStatics allAssignments "britway";
        directInterfaces = [ "veth0" ];

        # estuary's Routinator, over the mesh (britway has no memory to spare for one)
        rpki.validators.estuary.address = allAssignments.estuary.as211024.ipv6.address;

        sessions = {
          bgptools = lib.my.bgp.bgptools {
            neighbor = "2a0c:2f07:9459::b11";
            sourceAddress = assignments.vultr.ipv6.address;
          };

          upstream4_vultr = upstream 64515 "Vultr transit" "169.254.169.254" // vultr;
          upstream6_vultr = upstream 64515 "Vultr transit" "2001:19f0:ffff::1" // vultr // {
            localAddress = assignedV6;
          };
        };
      };
    };

    systemd = {
      services.bird.after = [ "systemd-networkd-wait-online@veth0.service" ];
      network = {
        config.networkConfig.ManageForeignRoutes = false;
      };
    };
  };
}
