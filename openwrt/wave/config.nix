{ lib, ... }:
# wave, the Cudy AX3000 dumb AP (see `docs/sites/home/aps.md`). It bridges its SSIDs onto the home
# VLANs over a single trunk and routes nothing.
let
  # 802.11k/v on every SSID, for roaming between the APs
  roaming = {
    ieee80211k = true;
    bss_transition = true;
  };
in
{
  board = "cudy,ap3000-v1";
  hostname = "wave";
  sshTarget = "root@192.168.72.14";

  uci = {
    system = {
      system = [{
        hostname = "wave";
        timezone = "GMT0IST,M3.5.0/1,M10.5.0";
        zonename = "Europe/Dublin";
        ttylogin = false;
        log_size = 128;
        urandom_seed = false;
      }];
      timeserver.ntp = {
        enabled = true;
        enable_server = false;
        server = map (n: "${toString n}.openwrt.pool.ntp.org") (lib.range 0 3);
      };
    };

    dropbear.dropbear.main = {
      enable = true;
      PasswordAuth = "off";
      RootPasswordAuth = "off";
      Port = 22;
    };

    network = {
      interface = {
        loopback = {
          device = "lo";
          proto = "static";
          ipaddr = [ "127.0.0.1/8" ];
        };

        # Primary management, holding the default route and resolver
        lo = {
          device = "br-lan.110";
          proto = "static";
          ipaddr = "192.168.72.14";
          netmask = "255.255.248.0";
          ip6addr = "2a0e:97c0:4d0:2::1:5/64";
          delegate = false;
          gateway = "192.168.79.254";
          ip6gw = "2a0e:97c0:4d0:2::ffff";
          dns = [ "192.168.79.254" "2a0e:97c0:4d0:2::ffff" ];
        };

        # Backup management on the native VLAN
        core = {
          device = "br-lan.1";
          proto = "static";
          ipaddr = "192.168.64.14";
          netmask = "255.255.255.0";
          delegate = false;
        };

        # Guest SSID only; wave has no address here
        untrusted = {
          device = "br-lan.120";
          proto = "none";
        };
      };

      device.brlan = {
        name = "br-lan";
        type = "bridge";
        ports = [ "eth0" ];
      };

      bridge-vlan = {
        v1 = {
          device = "br-lan";
          vlan = 1;
          ports = [ "eth0:u*" ];
        };
      } // lib.mapAttrs
        (_: vlan: {
          device = "br-lan";
          inherit vlan;
          ports = [ "eth0:t" ];
        })
        { v110 = 110; v120 = 120; };
    };

    wireless = {
      wifi-device = {
        radio0 = {
          type = "mac80211";
          path = "platform/soc/18000000.wifi";
          band = "2g";
          channel = "auto";
          htmode = "HE40";
          country = "IE";
          cell_density = 0;
          disabled = false;
        };

        # ch36 has the shortest DFS check of the 160 MHz blocks
        radio1 = {
          type = "mac80211";
          path = "platform/soc/18000000.wifi+1";
          band = "5g";
          channel = 36;
          htmode = "HE160";
          country = "IE";
          cell_density = 0;
          disabled = false;
        };
      };

      wifi-iface =
        lib.genAttrs [ "main5" "main2" ]
          (iface: roaming // {
            device = if iface == "main5" then "radio1" else "radio0";
            network = "lo";
            mode = "ap";
            ssid = "wlan0";
            encryption = "sae-mixed";
            key.secret = "wlan0";
            ocv = false;
          })
        // {
          guest2 = roaming // {
            device = "radio0";
            network = "untrusted";
            mode = "ap";
            ssid = "wlan1";
            encryption = "psk2";
            key.secret = "wlan1";
          };
        };
    };

    # The routers serve DHCP, RAs and DNS. Without dnsmasq, wave resolves through the routers directly
    # (`resolv.conf.auto`, from `lo`'s `dns`); odhcpd stays running but has no interfaces to serve.
    dhcp.dnsmasq = [{ disabled = true; }];

    # Management (SSH, LuCI) from `core` and `lo` only; nothing from the guest VLAN
    firewall = {
      defaults = [{
        syn_flood = true;
        input = "REJECT";
        output = "ACCEPT";
        forward = "REJECT";
      }];
      zone = {
        lan = {
          name = "lan";
          network = [ "core" "lo" ];
          input = "ACCEPT";
          output = "ACCEPT";
          forward = "ACCEPT";
        };
        untrustedzone = {
          name = "untrusted";
          network = [ "untrusted" ];
          input = "REJECT";
          output = "ACCEPT";
          forward = "REJECT";
        };
      };
    };

    prometheus-node-exporter-lua.prometheus-node-exporter-lua.main = {
      listen_interface = "lo";
      listen_port = 9100;
    };
  };
}
