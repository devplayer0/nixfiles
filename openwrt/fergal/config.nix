{ lib, ... }:
let
  ports = map (n: "lan${toString n}") (lib.range 1 8);
in
{
  board = "xikestor,sks8300-8x";
  hostname = "fergal";
  sshTarget = "root@192.168.64.30";

  uci = {
    system = {
      system = [{
        hostname = "fergal";
        timezone = "IST-1GMT0,M10.5.0,M3.5.0/1";
        zonename = "Europe/Dublin";
        ttylogin = false;
        log_size = 128;
        urandom_seed = false;
        clock_hourcycle = "h23";
        conloglevel = 8;
      }];
      timeserver.ntp.server = map (n: "${toString n}.openwrt.pool.ntp.org") (lib.range 0 3);
    };

    dropbear.dropbear.main = {
      enable = true;
      PasswordAuth = "on";
      RootPasswordAuth = "on";
      Port = 22;
    };

    network = {
      interface = {
        loopback = {
          device = "lo";
          proto = "static";
          ipaddr = [ "127.0.0.1/8" ];
        };

        # Management on the untagged VLAN 1 (`core` on jim's `sfp-spare`)
        lan = {
          device = "switch.1";
          proto = "static";
          ipaddr = "192.168.64.30";
          netmask = "255.255.255.0";
          gateway = "192.168.64.1";
          dns = "1.1.1.1";
        };
      };

      device = {
        switch = {
          name = "switch";
          type = "bridge";
          macaddr = "d0:aa:5f:01:bb:76";
        };
        switch_1 = {
          name = "switch.1";
          macaddr = "d0:aa:5f:01:bb:76";
        };
      }
      # The switch limits each port's frame size from its MTU, so jumbo `hi` needs it on every port
      // lib.genAttrs ports (name: { inherit name; mtu = 9000; });

      # Every VLAN on every cage, so a spare cage needs no reconfiguration: `core` untagged (also
      # fergal's management), `hi` and `lo` tagged
      bridge-vlan = {
        lan_vlan = {
          device = "switch";
          vlan = 1;
          ports = toString ports;
        };
      } // lib.mapAttrs
        (_: vlan: {
          device = "switch";
          inherit vlan;
          local = true;
          ports = map (p: "${p}:t") ports;
        })
        { vlan_hi = 100; vlan_lo = 110; };
    };

    # A switch routes nothing: management from `lan` only, in place of the stock router zones
    firewall = {
      defaults = [{
        syn_flood = true;
        input = "REJECT";
        output = "ACCEPT";
        forward = "REJECT";
      }];
      zone.lan = {
        name = "lan";
        network = [ "lan" ];
        input = "ACCEPT";
        output = "ACCEPT";
        forward = "REJECT";
      };
    };

    prometheus-node-exporter-lua.prometheus-node-exporter-lua.main = {
      listen_interface = "lan";
      listen_port = 9100;
    };
  };
}
