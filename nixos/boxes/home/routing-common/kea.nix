index: { lib, pkgs, config, assignments, allAssignments, inventory, ... }:
let
  inherit (builtins) attrValues elemAt filter;
  inherit (lib) mkForce concatStringsSep optional optionalAttrs sortOn;
  inherit (lib.my) net netbootKeaClientClasses;
  inherit (lib.my.c.home) domain searchDomains prefixes;

  dns-servers = [
    {
      ip-address = net.cidr.host 1 prefixes.core.v4;
      port = 5353;
    }
    {
      ip-address = net.cidr.host 2 prefixes.core.v4;
      port = 5353;
    }
  ];

  # Hosts on `network` with a MAC address, in order of address
  reservations = network:
    map
      (h: {
        hw-address = h.mac;
        ip-address = h.onLink.${network}.address.v4;
      })
      (sortOn (h: h.onLink.${network}.v4)
        (filter (h: h.mac != null && h.onLink ? ${network}) (attrValues inventory.hosts)));

  mkSubnet = { id, network, pools, dns ? inventory.networks.${network}.gateway.v4 }:
  let
    net' = inventory.networks.${network};
    reservations' = reservations network;
  in
  {
    inherit id;
    subnet = net'.prefix.v4;
    interface = "lan-${network}";
    option-data = [
      {
        name = "routers";
        data = net'.gateway.v4;
      }
      {
        name = "domain-name-servers";
        # By default the VRRP VIP, so DNS follows the master and clients never hit a dead router
        data = dns;
      }
    ] ++ optional (net'.mtu > 1500) {
      name = "interface-mtu";
      data = toString net'.mtu;
    };
    # One for each router
    pools = [ { pool = elemAt pools index; } ];
  } // optionalAttrs (reservations' != [ ]) { reservations = reservations'; };
in
{
  users = with lib.my.c.ids; {
    users.kea= {
      isSystemUser = true;
      uid = uids.kea;
      group = "kea";
    };
    groups.kea.gid = gids.kea;
  };

  systemd.services = {
    kea-dhcp4-server = {
      unitConfig.StartLimitIntervalSec = 0;
      preStart = ''
        ${config.systemd.package}/lib/systemd/systemd-networkd-wait-online \
          --interface=lan-hi:routable --interface=lan-lo:routable \
          --interface=lan-untrusted:routable --ipv4 --timeout=60
      '';
      serviceConfig = {
        Restart = "on-failure";
        RestartSec = 5;
        DynamicUser = mkForce false;
      };
    };
    kea-dhcp-ddns-server.serviceConfig.DynamicUser = mkForce false;
  };

  services = {
    kea = {
      dhcp4 = {
        enable = true;
        settings = {
          interfaces-config = {
            interfaces = [
              "lan-hi/${assignments.hi.ipv4.address}"
              "lan-lo/${assignments.lo.ipv4.address}"
              "lan-untrusted/${assignments.untrusted.ipv4.address}"
            ];
          };
          lease-database = {
            type = "memfile";
            persist = true;
            name = "/var/lib/kea/dhcp.leases";
          };

          option-data = [
            {
              name = "domain-name";
              data = domain;
            }
            {
              name = "domain-search";
              data = concatStringsSep ", " searchDomains;
              always-send = true;
            }
          ];
          client-classes = netbootKeaClientClasses {
            tftpIP = allAssignments.river.lo.ipv4.address;
            hostname = "boot.${domain}";
            systems = {
              sfh = "52:54:00:a5:7e:93";
              castle = "c8:7f:54:6e:17:0f";
            };
          };
          subnet4 = map mkSubnet [
            {
              id = 1;
              network = "hi";
              pools = [ "192.168.68.120 - 192.168.69.255" "192.168.70.0 - 192.168.71.240" ];
            }
            {
              id = 2;
              network = "lo";
              pools = [ "192.168.72.120 - 192.168.75.255" "192.168.76.0 - 192.168.79.240" ];
            }
            {
              id = 3;
              network = "untrusted";
              pools = [ "192.168.80.10 - 192.168.80.127" "192.168.80.128 - 192.168.80.250" ];
              dns = "1.1.1.1, 1.0.0.1";
            }
          ];
          ddns-send-updates = true;
          ddns-replace-client-name = "when-not-present";
          ddns-qualifying-suffix = "dyn.${domain}";
          ddns-generated-prefix = "ip";
          ddns-update-on-renew = true;

          dhcp-ddns.enable-updates = true;
        };
      };

      dhcp-ddns = {
        enable = true;
        settings = {
          forward-ddns.ddns-domains = [
            {
              name = "dyn.${domain}.";
              inherit dns-servers;
            }
          ];
        };
      };
    };
  };
}
