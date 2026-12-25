{ lib, ... }:
let
  inherit (lib.my.c) britnet;
in
{
  nixos.inventory = {
    sites.britnet.code = "bhx1";

    # All Host's network in Birmingham
    networks.allhost = {
      kind = "uplink";
      site = "britnet";
      prefix = {
        v4 = "77.74.199.0/24";
        v6 = "2a12:ab46:5344:99::/64";
      };
      inherit (britnet) domain;
      # The IPv6 gateway is outside the prefix
      gateway = {
        v4 = "77.74.199.1";
        v6 = "2a12:ab46:5344::1";
      };
    };

    # WireGuard VPN that `britnet` terminates
    networks.brittunnel = {
      kind = "vpn";
      site = "britnet";
      prefix = { inherit (britnet.prefixes.vpn) v4 v6; };
      gateway.host = "britnet";
    };

    hosts.britnet.onLink = {
      allhost = {
        v4 = britnet.pubV4;
        v6 = "::a";
      };
      brittunnel = {
        v4 = 1;
        v6 = "::1";
      };
    };
  };
}
