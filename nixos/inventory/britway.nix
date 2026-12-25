{ lib, ... }:
let
  inherit (lib.my.c) britway;
in
{
  nixos.inventory = {
    sites.britway.code = "lon1";

    # Vultr's network in London
    networks.vultr = {
      kind = "uplink";
      site = "britway";
      prefix = {
        v4 = "45.76.140.0/23";
        inherit (britway.prefixes.vultr) v6;
      };
      inherit (britway) domain;
      gateway = {
        v4 = "45.76.140.1";
        ra = true;
      };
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
      };
    };
  };
}
