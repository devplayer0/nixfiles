# huginn

The home-site monitoring collector, running as a container on [`sfh`](../README.md). Scrapes the
home NixOS boxes and network gear and remote-writes metrics to
[`heimdall`](../../../colony/shill/containers/heimdall.md).

- **Source:** [`nixos/boxes/home/palace/vms/sfh/containers/huginn.nix`](../../../../../nixos/boxes/home/palace/vms/sfh/containers/huginn.nix)
- **Host:** NixOS container on `sfh`
- **nixpkgs:** `mine`

## Role

- **Home monitoring scraper** (`my.monitoring.scraper`): runs `vmagent`, `blackbox_exporter`, and
  `snmp_exporter`, scraping all `home` boxes (including `slop-cannon` and `nix-meister` on
  `untrusted`, Home Assistant `/api/prometheus` using the shared `hass/cli-token.txt` secret,
  SNMPv3 gear `jim`/`dave`/`vibe`/`ups`/`shytzel`, and OpenWrt exporters on `wave` and `fergal`)
  and remote-writing to `heimdall` over `mesh` with local disk buffering.
- **Blackbox probes:** probes home DNS VIPs/routers, switches, APs, `ups`, `palace-kvm`, `fergal`,
  inter-site mesh peers, and public internet endpoints.
- Not a deploy-rs target (`my.deploy.enable = false`) — rendered via `my.asContainer` and started
  by `sfh`'s `my.containers.instances` (deployed as `sfh.container-huginn`).

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this box: `huginn`).

## Networking

Two MACVLAN interfaces come from `sfh`'s container NICs: `host0` on `ctrs-hi` carries the `hi`
assignment (`huginn-ctr`, default gateway via the VIP), while `lan-core` on `ctrs-core` carries
the gatewayless `core` assignment (`huginn-ctr-core`) so `huginn` can reach switches on the
management network (`shytzel`, `brian`, `fergal`).

## Notable config files

- [`nixos/boxes/home/palace/vms/sfh/containers/huginn.nix`](../../../../../nixos/boxes/home/palace/vms/sfh/containers/huginn.nix) —
  container system: `vmagent`, `blackbox_exporter`, `snmp_exporter`, scrape targets, assignments.
- [`nixos/boxes/home/palace/vms/sfh/default.nix`](../../../../../nixos/boxes/home/palace/vms/sfh/default.nix) —
  the `sfh` side: container instance and MACVLAN wiring.
