{ lib, pkgs, config, assignments, allAssignments, ... }:
let
  inherit (lib.my.c.britway) assignedV6;
  inherit (lib.my.c.as211024.aggregates) v6;
  tailscale = lib.my.c.tailscale.prefix;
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
        # BIRD 3 takes more memory than britway has room for; this BIRD 2 has a fix to BMP's
        # table feed
        package = pkgs.bird2-bmp;
        routerIdFrom = "veth0";
        site = lib.my.c.as211024.bgpSites.britway;
        # Shows others' routes to our prefixes, as filtered
        allowLocalAs = true;

        prefixes = {
          "${assignments.vultr.ipv4.address}/32".announce = false;
          ${v6.internal} = { };
          # Reached over the mesh, but only announced from `estuary`
          ${v6.colony}.announce = false;
          ${v6.home} = { };

          # Internal, for our other routers
          ${tailscale.v4} = { announce = false; ibgp = true; };
          ${tailscale.v6} = { announce = false; ibgp = true; };
        };
        statics = lib.my.bgp.meshStatics // {
          ${tailscale.v4}.interface = "tailscale0";
          ${tailscale.v6}.interface = "tailscale0";
        };
        ibgp = lib.my.bgp.meshIbgp { name = "britway"; inherit allAssignments; } // {
          enable = true;
        };
        directInterfaces = [ "veth0" ];

        # estuary's Routinator, over the mesh (britway has no memory to spare for one)
        rpki.validators.estuary.address = allAssignments.estuary.mesh.ipv6.address;

        # To the looking glass
        bmp = {
          enable = true;
          station.address = allAssignments.heimdall.internal.ipv6.address;
          # Traceroute and ping from here, over the mesh
          probe = {
            enable = true;
            address = assignments.mesh.ipv6.address;
          };
        };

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
