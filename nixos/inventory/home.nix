{ lib, config, ... }:
let
  inherit (builtins) listToAttrs mapAttrs;
  inherit (lib) imap1 mkMerge nameValuePair;
  inherit (lib.my) net;
  inherit (lib.my.c) as211024;
  inherit (lib.my.c.home) domain vlans prefixes vips routers;

  inherit (config.nixos.inventory) hosts;

  # A LAN whose gateway is a VIP that floats between the routers
  lan = name: gateway: {
    site = "home";
    prefix = { inherit (prefixes.${name}) v4 v6; };
    inherit domain;
    vlan = vlans.${name};
    inherit (prefixes.${name}) mtu;
    gateway = {
      host = gateway;
      ra = true;
    };
  };

  # A VIP on `network` that floats between the routers
  routerVIP = network: {
    kind = "vip";
    owners = routers;
    onLink.${network} = { inherit (vips.${network}) v4 v6; };
  };

  # A public /32 (`index` in the site's block), routed to a host's address on the network `via`.
  # `name` is the public address, and the `via` address for IPv6; `<via>.<name>` is for traffic
  # that should stay on the LAN.
  public = { name, index, via ? "hi" }: {
    onLink.${via}.name = "${via}.${name}";
    routed.pub = {
      prefix = "${net.cidr.host index as211024.blocks.v4.home}/32";
      inherit via;
    };
    dns = {
      inherit name;
      a = "pub";
      aaaa = via;
    };
  };

  # `index` is from 1, in the order of `lib.my.c.home.routers`
  router = index: name: {
    onLink = {
      core = {
        v4 = index;
        name = "${name}-core";
      };
      hi = {
        v4 = index;
        v6 = "::${toString index}";
        name = "${name}-hi";
      };
      lo = {
        v4 = index;
        v6 = "::${toString index}";
        name = "${name}-lo";
      };
      untrusted = {
        v4 = index;
        v6 = "::${toString index}";
        name = "${name}-ut";
      };
      mesh = {
        v4 = index + 1;
        v6 = "::1:0:0:${toString index}";
        name = "mesh.${name}";
        # The rest of the Internet is reached through `britway`
        gateway.v6 = hosts.britway.onLink.mesh.address.v6;
      };
    };
  };
in
{
  nixos.inventory = {
    sites.home.code = "dub1";

    networks = {
      # Between the routers, and for managing network devices
      core = {
        site = "home";
        prefix = { inherit (prefixes.core) v4; };
        inherit domain;
        mtu = 1500;
      };
      hi = lan "hi" "router-hi";
      lo = lan "lo" "router-lo";
      # The routers limit traffic from here to the Internet
      untrusted = lan "untrusted" "router-ut";
    };

    hosts = mkMerge [
      (listToAttrs (imap1 (i: name: nameValuePair name (router i name)) routers))

      {
        router-hi = routerVIP "hi";
        router-lo = routerVIP "lo";
        router-ut = routerVIP "untrusted";
        router-mesh = mkMerge [
          (routerVIP "mesh")
          {
            site = "home";
            dns.name = "mesh";
          }
        ];

        river = {
          kind = "vm";
          parent = "palace";
          # Storage traffic has an interface of its own on `hi`
          onLink.rdma = {
            network = "hi";
            v4 = 3;
            mask.v4 = 32;
            name = "river-rdma";
            visible = false;
          };
        };

        castle = mkMerge [
          (public { name = "castle"; index = 1; })
          {
            mac = "24:8a:07:a8:fe:3a";
            onLink = {
              hi = {
                v4 = 40;
                v6 = "::3:1";
                slaac = true;
                # Set on the parent interface instead
                mtu = null;
              };
              # From DHCP
              lo = {
                v4 = 40;
                name = "lo.castle";
              };
            };
          }
        ];

        palace = mkMerge [
          (public { name = "palace"; index = 2; })
          {
            onLink = {
              hi = {
                v4 = 22;
                v6 = "::2:1";
                slaac = true;
              };
              core = {
                v4 = 20;
                name = "palace-core";
              };
            };
          }
        ];

        cellar = mkMerge [
          (public { name = "cellar"; index = 3; })
          {
            kind = "vm";
            parent = "palace";
            onLink.hi = {
              v4 = 80;
              v6 = "::4:1";
              slaac = true;
            };
          }
        ];
        nix-meister = mkMerge [
          (public { name = "nix-meister"; index = 8; via = "untrusted"; })
          {
            kind = "vm";
            parent = "palace";
            onLink.untrusted = {
              v4 = 6;
              v6 = "::6";
              slaac = true;
            };
          }
        ];
        # Can also migrate to `castle`
        slop-cannon = mkMerge [
          (public { name = "slop-cannon"; index = 9; via = "untrusted"; })
          {
            kind = "vm";
            parent = "palace";
            onLink.untrusted = {
              v4 = 5;
              v6 = "::5";
              slaac = true;
            };
          }
        ];
        sfh = mkMerge [
          (public { name = "sfh"; index = 4; })
          {
            kind = "vm";
            parent = "palace";
            onLink.hi = {
              v4 = 81;
              v6 = "::4:2";
              slaac = true;
            };
          }
        ];

        unifi = mkMerge [
          (public { name = "unifi-ctr"; index = 7; })
          {
            kind = "container";
            parent = "sfh";
            onLink = {
              hi = {
                v4 = 100;
                v6 = "::5:1";
                slaac = true;
              };
              core = {
                v4 = 21;
                name = "unifi-ctr-core";
              };
            };
          }
        ];
        hass = mkMerge [
          (public { name = "hass-ctr"; index = 5; })
          {
            kind = "container";
            parent = "sfh";
            onLink = {
              hi = {
                v4 = 103;
                v6 = "::5:3";
                slaac = true;
                altNames = [ "frigate" ];
              };
              lo = {
                v4 = 103;
                v6 = "::5:3";
                slaac = true;
                name = "hass-ctr-lo";
                # The default route is over `hi`
                gateway.v4 = null;
              };
            };
          }
        ];
        huginn = mkMerge [
          (public { name = "huginn-ctr"; index = 6; })
          {
            kind = "container";
            parent = "sfh";
            onLink = {
              hi = {
                v4 = 104;
                v6 = "::5:4";
                slaac = true;
              };
              core = {
                v4 = 22;
                name = "huginn-ctr-core";
              };
            };
          }
        ];
        doorman = {
          kind = "container";
          parent = "sfh";
          dns.name = "doorman-ctr";
          onLink.hi = {
            v4 = 105;
            v6 = "::5:5";
            slaac = true;
          };
        };

        # Here only for staging: its 10G link is on `hi` until it's racked at colony
        portcullis.onLink.hi = {
          v4 = 41;
          v6 = "::6:1";
          slaac = true;
        };
      }

      # Switches and APs, managed by hand (see `docs/sites/home/switches.md` and `aps.md`). `core` is
      # the backup management address of those that are on another network too.
      (mapAttrs (_: h: h // { kind = "device"; }) {
        jim.onLink = {
          core = { v4 = 10; name = "jim-core"; };
          hi = { v4 = 10; v6 = "::1:1"; };
          lo = { v4 = 10; v6 = "::1:1"; name = "jim-lo"; };
        };
        dave.onLink = {
          core = { v4 = 11; name = "dave-core"; };
          hi = { v4 = 11; v6 = "::1:2"; };
          lo = { v4 = 11; v6 = "::1:2"; name = "dave-lo"; };
        };
        shytzel.onLink.core.v4 = 12;
        brian.onLink.core.v4 = 13;

        wave.onLink = {
          core = { v4 = 14; name = "wave-core"; };
          lo = { v4 = 14; v6 = "::1:5"; };
        };
        vibe.onLink = {
          core = { v4 = 15; name = "vibe-core"; };
          hi = { v4 = 15; v6 = "::1:6"; };
          lo = { v4 = 15; v6 = "::1:6"; name = "vibe-lo"; };
        };

        # Here only for staging, like `portcullis`
        fergal.onLink.core.v4 = 30;
      })

      # Other devices, most of them on DHCP reservations
      (mapAttrs (_: h: h // { kind = "device"; }) {
        ups.onLink.lo.v4 = 20;
        palace-kvm.onLink.lo.v4 = 21;

        avr = {
          mac = "8c:a9:6f:30:03:6b";
          onLink.lo.v4 = 41;
        };
        tv = {
          mac = "00:a1:59:b8:4d:86";
          onLink.lo.v4 = 42;
        };
        android-tv = {
          mac = "b8:7b:d4:95:c6:74";
          onLink.lo.v4 = 43;
        };
        hass-panel = {
          mac = "80:30:49:cd:d7:51";
          onLink.lo.v4 = 44;
        };
        reolink-living-room = {
          mac = "ec:71:db:30:69:a4";
          onLink.lo.v4 = 45;
        };
        nixlight = {
          mac = "00:4b:12:3b:d3:14";
          onLink.lo.v4 = 46;
        };
      })
    ];
  };
}
