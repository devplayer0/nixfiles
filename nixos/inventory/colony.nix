{ lib, ... }:
let
  inherit (builtins) mapAttrs;
  inherit (lib) mkMerge toHexString toLower;
  inherit (lib.my) net;
  inherit (lib.my.c.colony) domain pubV4 prefixes;

  # An internal network that `gateway` routes
  internal = name: gateway: {
    site = "colony";
    prefix = {
      inherit (prefixes.${name}) v4;
      v6 = prefixes.${name}.v6 or null;
    };
    inherit domain;
    gateway = {
      host = gateway;
      ra = true;
    };
  };

  # A public /32 (`address`), routed to a host's address on the network `via`. `name` is the public
  # address, and the `via` address for IPv6; `<name>-routing` is the internal IPv4 address.
  public = { name, address, via ? "vms" }: {
    onLink.${via} = {
      slaac = true;
      name = "${name}-routing";
      old.key = "routing";
    };
    routed.pub = {
      prefix = "${address}/32";
      inherit via;
      # The reverse zone is ColoClue's
      genPTR = false;
      old = {
        key = "internal";
        ownsV6 = true;
      };
    };
    dns = {
      inherit name;
      a = "pub";
      aaaa = via;
    };
  };

  shillContainer = name: index: {
    kind = "container";
    parent = "shill";
    dns.name = "${name}-ctr";
    onLink.ctrs = {
      v4 = index;
      # The same index
      v6 = "::${toLower (toHexString index)}";
      slaac = true;
      old.key = "internal";
    };
  };
  whaleContainer = _: index: {
    kind = "container";
    parent = "whale2";
    onLink.oci = {
      v4 = index;
      v6 = "::${toString index}";
      old.key = "internal";
    };
  };
in
{
  nixos.inventory = {
    sites.colony.code = "ams1";

    networks = {
      # ColoClue's network in Haarlem
      coloclue = {
        kind = "uplink";
        site = "colony";
        prefix = {
          v4 = "94.142.240.0/24";
          v6 = "2a02:898:0:20::/64";
        };
        inherit domain;
        gateway = {
          v4 = "94.142.240.254";
          v6 = "2a02:898:0:20::1";
        };
      };

      base = internal "base" "estuary";
      vms = internal "vms" "colony";
      ctrs = internal "ctrs" "shill";
      oci = internal "oci" "whale2";

      # WireGuard VPN that the `qclk` container terminates
      qclk = {
        kind = "vpn";
        site = "colony";
        prefix = { inherit (prefixes.qclk) v4; };
        gateway.host = "qclk";
      };
    };

    hosts = mkMerge [
      {
        colony = mkMerge [
          (public { name = "colony"; address = net.cidr.host 0 prefixes.vip1; via = "base"; })
          {
            dns.altNames = [ "vm" ];
            onLink = {
              base = {
                v4 = 2;
                v6 = "::2";
              };
              vms = {
                v4 = 1;
                v6 = "::1";
                name = "colony-vms";
              };
            };
          }
        ];

        estuary = {
          kind = "vm";
          parent = "colony";
          dns = {
            name = "estuary-vm";
            altNames = [ "fw" ];
          };
          onLink = {
            coloclue = {
              v4 = pubV4;
              v6 = "::329:1";
              # The reverse zones are ColoClue's
              genPTR = {
                v4 = false;
                v6 = false;
              };
              old.key = "internal";
            };
            base = {
              v4 = 1;
              v6 = "::1";
              name = "estuary-vm-base";
            };
            mesh = {
              v4 = 1;
              v6 = "::1";
              name = "mesh.estuary-vm";
            };
          };
        };

        shill = mkMerge [
          (public { name = "shill-vm"; address = net.cidr.host 1 prefixes.vip1; })
          {
            kind = "vm";
            parent = "colony";
            dns.altNames = [ "ctr" ];
            onLink = {
              vms = {
                v4 = 2;
                v6 = "::2";
              };
              ctrs = {
                v4 = 1;
                v6 = "::1";
                name = "shill-vm-ctrs";
              };
            };
          }
        ];
        whale2 = mkMerge [
          (public { name = "whale-vm"; address = net.cidr.host 2 prefixes.vip1; })
          {
            kind = "vm";
            parent = "colony";
            dns.altNames = [ "oci" ];
            onLink = {
              vms = {
                v4 = 3;
                v6 = "::3";
              };
              oci = {
                v4 = 1;
                v6 = "::1";
                name = "whale-vm-oci";
                visible = false;
              };
            };
          }
        ];
        git = mkMerge [
          (public { name = "git-vm"; address = net.cidr.host 0 prefixes.vip3; })
          {
            kind = "vm";
            parent = "colony";
            onLink.vms = {
              v4 = 4;
              v6 = "::4";
            };
          }
        ];
      }

      (mapAttrs shillContainer {
        middleman = 2;
        vaultwarden = 3;
        colony-psql = 4;
        chatterbox = 5;
        jackflix = 6;
        object = 7;
        toot = 8;
        waffletail = 9;
        qclk = 10;
        gam = 11;
        heimdall = 12;
      })
      {
        colony-psql.dns.altNames = [ "colony-psql" ];
        waffletail.onLink.tailscale = {
          v4 = 5;
          v6 = "::5";
          mask = {
            v4 = 32;
            v6 = 128;
          };
          name = "waffletail";
        };
        qclk.onLink.qclk = {
          v4 = 1;
          name = "qclk";
        };
      }

      (mapAttrs whaleContainer {
        valheim-oci = 2;
        simpcraft-oci = 3;
        simpcraft-staging-oci = 4;
        enshrouded-oci = 5;
        kevcraft-oci = 6;
        kinkcraft-oci = 7;
        graeme-oci = 8;
      })
    ];
  };
}
