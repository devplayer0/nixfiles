{ lib, ... }:
let
  inherit (lib.my.c.colony) prefixes;
in
{
  # AS211024's L2 mesh between the sites' routers (see `docs/networking.md`). Each router's
  # address is named under its own site's subdomain of `lib.my.c.as211024.domain`.
  nixos.inventory.networks.mesh = {
    kind = "mesh";
    prefix = { inherit (prefixes.mesh) v4 v6; };
  };
}
