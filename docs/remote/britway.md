# britway

A Vultr VPS in London (`lon1`) acting as the network edge node: the self-hosted Tailscale
control plane, a tailnet exit node, and the BGP speaker for AS211024.

- **Source:** [`nixos/boxes/britway/`](../../nixos/boxes/britway)
- **Host:** VPS at Vultr (London, `lon1`)
- **nixpkgs:** `mine`

## Platform

| Component | Allocation |
|---|---|
| Virtualisation | Vultr VC2 virtual guest on a QEMU-compatible platform |
| Compute | 2 vCPUs and 2 GiB RAM |
| Storage | 65 GiB virtio disk with separate ext4 filesystems for `/boot`, `/nix` and `/persist`; root is tmpfs |

## Role

- **Headscale** — the self-hosted Tailscale control plane at `hs.nul.ie`; every other box's
  `tailscaled` logs in here (`--login-server=https://hs.nul.ie`). Google OIDC for auth,
  SQLite state, MagicDNS under `ts.nul.ie`, and split DNS pointing the colony/home domains
  at their internal resolvers.
- **Tailscale exit node** — advertises `--advertise-exit-node` plus routes to the home v4/v6
  prefixes; tailnet traffic is SNATed out `veth0` (v4 to the Vultr public IP, v6 to the
  `mesh` address).
- **BGP edge** — BIRD 2 (`treehouse`'s `bird2-bmp`, with a fix to BMP's table feed) speaks BGP as AS211024 to Vultr transit (AS64515, separate v4/v6
  sessions authenticated with a password from `britway/bgp-password-vultr.conf`) and exports
  everything to a `bgp.tools` monitoring session. It announces the internal and home IPv6
  prefixes documented in [networking](../networking.md#domains); the home /48 comes from the
  home routers over [iBGP](../networking.md#ibgp-over-the-mesh), and goes out only while it does.
  Colony's /48 comes from `estuary` the same way, but only `estuary` announces it.
  Vultr starts every path
  with its private ASNs 64515 and 65534, which BIRD strips on import before the
  [bogon checks](../networking.md#bgp). It sends its sessions' routes over BMP to the
  [looking glass](../sites/colony/shill/containers/heimdall.md#looking-glass).
- **RPKI validation** — BIRD checks route origins against the
  [Routinator](https://routinator.docs.nlnetlabs.nl/) on
  [`estuary`](../sites/colony/estuary.md#rpki-validator):
  - It fills BIRD's `rpki4` / `rpki6` tables over RTR, across the mesh to estuary's `mesh`
    address.
  - britway doesn't run a validator itself: with a full table in BIRD, its 2 GiB has no room
    for one.
  - Routes that fail route origin validation are rejected on import from external sessions.
    `import keep filtered` keeps them visible: list them with `birdc show route filtered`.
  - The BGP sessions keep an `import table`, so BIRD re-runs the import filter whenever the
    validated data changes.
  - If the validator goes away, BIRD keeps its last data for two days; after that, routes are
    accepted unvalidated.
- **nginx** — reverse proxy fronting headscale (`hs.nul.ie` → `localhost` headscale port),
  with a wildcard ACME cert for `nul.ie` issued via Cloudflare DNS.

## Network assignments

See the consolidated [network assignments](../networking.md#box-assignments) table (this box: `britway`).

## Networking

- Two assignments: `vultr` on the provider interface `veth0` (renamed by MAC), and `mesh`
  on the `l2mesh` VXLAN interface (`my.vpns.l2`) — member of the shared mesh (see
  [The AS211024 L2 mesh](../networking.md#the-as211024-l2-mesh)).
- Colony and home traffic goes over the `mesh` interface, routed by
  [iBGP](../networking.md#ibgp-over-the-mesh) with `estuary` and the home routers.
  `britway` sends them Tailscale's prefixes. A separate `ts-extra`
  routing table with a policy rule on `tailscale0` ingress also sends Tailscale-sourced v6
  traffic for colony via `estuary`, even while iBGP has no route for it.
- The firewall trusts the `mesh` prefixes (`lib.my.c.as211024.nftTrust`) and
  `tailscale0`; `iperf3` runs with an open port for bandwidth testing.

## Notable config files

- [`nixos/boxes/britway/default.nix`](../../nixos/boxes/britway/default.nix) — system, assignments, networkd, firewall/SNAT.
- [`nixos/boxes/britway/bgp.nix`](../../nixos/boxes/britway/bgp.nix) — BGP sessions (Vultr transit, `bgp.tools`), prefixes and RPKI, as [`my.bgp`](../networking.md#bgp) options.
- [`nixos/boxes/britway/nginx.nix`](../../nixos/boxes/britway/nginx.nix) — nginx vhosts + ACME.
- [`nixos/boxes/britway/tailscale.nix`](../../nixos/boxes/britway/tailscale.nix) — headscale + the tailnet node itself.
