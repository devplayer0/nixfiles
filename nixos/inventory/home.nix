{ lib, ... }:
let
  inherit (lib.my) net;
  inherit (lib.my.c) as211024;
  inherit (lib.my.c.home) domain vlans prefixes vips hiMTU;

  # A public /32 from the site's block, routed to a box on one of its networks
  pub = index: "${net.cidr.host index as211024.blocks.v4.home}/32";
in
{
  nixos.inventory = {
    networks.hi = {
      site = "home";
      prefix = { inherit (prefixes.hi) v4 v6; };
      inherit domain;
      vlan = vlans.hi;
      mtu = hiMTU;
      # TODO: Set `gateway.host` to the `router-hi` VIP once the routers move into the inventory.
      # IPv6 routes come from router advertisements.
      gateway.v4 = vips.hi.v4;
    };

    hosts.castle = {
      onLink.hi = {
        v4 = 40;
        v6 = "::3:1";
        slaac = true;
        name = "hi.castle";
        # Set on the parent interface instead
        mtu = null;
      };
      routed.pub = {
        prefix = pub 1;
        via = "hi";
      };
      # `castle` is the public address, and the `hi` address for IPv6
      dns = {
        a = "pub";
        aaaa = "hi";
      };
    };
  };
}
