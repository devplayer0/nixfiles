{ lib, ... }:
let
  inherit (lib.my.c) as211024 britway;
in
{
  nixos.inventory = {
    # Vultr's network in London
    networks.vultr = {
      kind = "uplink";
      site = "britway";
      prefix = {
        v4 = "45.76.140.0/23";
        inherit (britway.prefixes.vultr) v6;
      };
      inherit (britway) domain;
      # IPv6 routes come from router advertisements
      gateway.v4 = "45.76.140.1";
    };

    hosts.britway.onLink = {
      vultr = {
        v4 = britway.pubV4;
        v6 = "::1";
        slaac = true;
      };
      mesh = {
        v4 = 5;
        v6 = "::2:0:0:1";
        name = "mesh.britway";
        domain = "lon1.${as211024.domain}";
      };
    };
  };
}
