{ lib, ... }:
let
  inherit (lib.my.c) tailscale;
in
{
  # The tailnet that headscale on `britway` runs. Clients get their addresses from headscale; only
  # those that something else refers to are recorded.
  nixos.inventory.networks.tailscale = {
    kind = "vpn";
    prefix = { inherit (tailscale.prefix) v4 v6; };
  };
}
