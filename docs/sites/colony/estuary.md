# estuary

The colony edge router and firewall — the box that holds colony's public IPs
and connects everything else at the site to the internet.

- **Source:** [`nixos/boxes/colony/vms/estuary/`](../../../nixos/boxes/colony/vms/estuary)
  (`default.nix`, `bgp.nix`, `rpki.nix`, `dns.nix`, `bandwidth.nix`)
- **Host:** VM on `colony` (gets the WAN NIC by PCI passthrough)
- **nixpkgs:** `mine-stable`

## Role

- **Edge routing / firewall / NAT** — owns the colony public IPv4/IPv6 assignments, NATs outbound
  traffic, and port-forwards inbound services (see [Firewall and NAT](#firewall-and-nat)).
- **DNS** — PowerDNS authoritative server *and* recursor (see [DNS](#dns)).
- **BGP** — BIRD 3 speaking AS211024 with upstreams, IXP route servers and
  direct peers (see [BGP](#bgp)).
- **VPNs** — the `mesh` L2 VXLAN interface plus three point-to-point WireGuard
  tunnels (see [VPNs](#vpns)).
- **Misc** — `iperf3` server.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box: `estuary`).

## WAN and IXP VLANs

- `wan` — the passed-through `igb` NIC (9000 MTU, enlarged rings). It carries
  the plain upstream uplink (static v4/v6 with gateways from the `internal`
  assignment) plus the tagged `ifog` and `clue-ix` VLANs.
- `ifog` (VLAN 409) is an iFog QinQ transport that carries the IXP VLANs as
  nested tags. `clue-ix` sits directly on `wan`:

| Interface | Parent | VLAN | IPv4 | IPv6 | Purpose |
|---|---|---|---|---|---|
| `clue-ix` | `wan` | 121 | `185.0.26.43/24` | `2001:7f8:154::21:1024:1/64` | Clue-IX peering LAN |
| `frys-ix` | `ifog` | 701 | `185.1.160.196/23` | `2001:7f8:10f::3:3850:196/64` | Frys-IX peering LAN |
| `nl-ix` | `ifog` | 1845 | `193.239.116.145/22` | `2001:7f8:13::a521:1024:1/64` | NL-ix peering LAN |
| `fogixp` | `ifog` | 1147 | `185.1.147.159/24` | `2001:7f8:ca:1::159/64` | FogIXP peering LAN |
| `ifog-transit` | `ifog` | 702 | — | `2a0c:9a40:100f:370::2/64` | iFog IPv6 transit |

The IXP interfaces run at 1500 MTU with DHCP/RA/LLDP off; an nftables `ixp`
chain rejects non-IP/ARP ethertypes in both directions.

- `base` — colony base network; sends RAs and serves DNS to the site, and
  routes the `vms`/`ctrs`/`oci`, Tailscale, `qclk`, `vip*` and customer
  prefixes back via `colony`.
- `mesh` — the L2 mesh interface (see VPNs).

## Firewall and NAT

`my.firewall` (nftables). Inbound port forwards (`my.firewall.nat.forwardPorts`,
driven by the shared `lib.my.c.colony.firewallForwards` list):

| Service | Forwarded to |
|---|---|
| HTTP/S, Matrix federation | `middleman` |
| Git | `git` |
| Game servers | OCI servers on `whale2`, `gam` |
| Tailscale | `waffletail` |
| `qclk` WireGuard | `qclk` |

Besides the forwards, `extraRules` defines:

- `routing-tcp` / `routing-udp` chains — the inbound allow-list for new
  connections from `wan`/`mesh`/IXPs towards internal services (SSH
  anywhere, otherwise per-service v4/v6 rules mirroring `firewallForwards`).
- `filter-routing` — applied to `wan`/`mesh`/IXPs → `base` forwards;
  customer prefixes (`mail`/`darts` v4, `cust.v6`) are accepted wholesale, the
  rest goes through the `routing-*` chains.
- SNAT: everything from `prefixes.all.v4` leaving non-`mesh` interfaces is
  NATed to the public IP; the WireGuard tunnel prefixes get their own SNAT
  addresses.
- DNS redirect: DNS traffic arriving at estuary's own public addresses is
  redirected to port 5353 (the authoritative server) — see below.

## DNS

Both halves are PowerDNS ([`dns.nix`](../../../nixos/boxes/colony/vms/estuary/dns.nix)). The live
forward and reverse records are listed in the generated [DNS reference](../../reference/dns.md).

### Authoritative

`my.pdns.auth`, listening on `0.0.0.0:5353` / `[::]:5353`. Primary for
`ams1.int.nul.ie`, `100.10.in-addr.arpa`, the `2a0e:97c0:4d2::/48` and
`2a0e:97c0:4df::/48` reverse zones, `as211024.net` and `157.11.145.in-addr.arpa` (see
[Domains](../../networking.md#domains) and [IPv4 block](../../networking.md#ipv4-block)).
HE is secondary for all but the private `100.10.in-addr.arpa`.

- **Home reverse zone:** `estuary` is a secondary for `2a0e:97c0:4d0::/48`, transferred over the
  mesh from the home routers (which NOTIFY it), and passes it on to HE.
- **NS sets:** the public zones (including `ams1.int.nul.ie`) list `lib.my.c.as211024.nameservers`: `ns.ams1.int.nul.ie`
  (`estuary`'s mesh addresses), `ns2.ams1.int.nul.ie` (its ColoClue addresses) and HE's
  `ns1`–`ns5.he.net`.

- Zone contents are largely generated from the
  [network inventory](../../networking.md#network-inventory)
  (`lib.my.dns.fwdRecords` / `ptrRecords`); `ALIAS` records
  (with `expand-alias`) point the zone apex at estuary itself. Zone transfers carry the
  addresses they resolve to (`outgoing-axfr-expand-alias`), as HE doesn't know `ALIAS`.
- AXFR is allowed to HE.net's secondary and the trusted internal/site-egress sources used by the
  generated DNS reference.
- `_acme-challenge` is a LUA `TXT` record answered from a file (DNS-01 issuance). HE can't
  serve `LUA`, so `ams1.int.nul.ie` and `as211024.net` delegate `_acme-challenge` to child zones
  only `estuary` serves.
- Reached publicly via the NAT redirect of port 53 → 5353; the `base` side also
  accepts DNS directly.

### Recursor

`my.pdns.recursor` (`pdns-recursor`), listening on localhost and the `base`
addresses, serving `prefixes.all` and the Tailscale prefixes.

- Authoritative zones are forwarded back to `127.0.0.1:5353` (with NOTIFY
  support, so changes show up immediately).
- A small Lua `preresolve` hook rewrites `nix-cache.nul.ie` →
  `http.ams1.int.nul.ie` so cache traffic stays on-site.

## BGP

BIRD 3 speaking **AS211024**, configured with [`my.bgp`](../../networking.md#bgp) in
[`bgp.nix`](../../../nixos/boxes/colony/vms/estuary/bgp.nix):

| Peer | ASN | Role | Where / notes |
|---|---|---|---|
| ColoClue | AS8283 | Upstream | `dc6-1` and `dc6-2`, v4+v6 |
| iFog | AS34927 | Upstream | IPv6 transit |
| Hurricane Electric | AS6939 | Upstream | IPv6 over Frys-IX |
| Clue-IX | AS218511 | IXP route server | rs1/rs2; `rs_client` role and GTSM |
| Frys-IX | AS56393 | IXP route server | |
| NL-ix | AS34307 | IXP route server | lower preference |
| FogIXP | AS47498 | IXP route server | |
| LUJE.net | AS212855 | Direct peer | Clue-IX/Frys-IX/FogIXP/NL-ix (v4+v6); NL-ix lower preference |
| jurrian | AS212635 | Direct peer | |
| Meta | AS32934 | Direct peer | Frys-IX/NL-ix |
| Cloudflare | AS13335 | Direct peer | Frys-IX |
| Apple | AS714 | Direct peer | NL-ix |
| HE | AS6939 | Direct peer | Frys-IX (v4) |
| bgp.tools | AS212232 | Monitoring | multihop collector, `add paths` |

Statics originate the site prefixes: the `vip*` ranges via `base` and the
ams1/internal v6 prefixes via `base`/`mesh`.

- **iBGP:** sessions with `britway` and the home routers over the mesh announce colony's
  private IPv4 and IPv6 /48 and learn home's IPv4 and /48 (see
  [iBGP over the mesh](../../networking.md#ibgp-over-the-mesh)). They ignore `britway`'s
  Tailscale routes, as colony reaches the tailnet through its own node,
  [`waffletail`](shill/containers/waffletail.md).
- **Announcements:** the `vip*` ranges go only to ColoClue. The home /48 isn't announced from
  here.
- **NL-ix:** sessions there sit one below the normal preference for their role, for direct
  peers (Meta included) and route servers alike.
- **RPKI:** routes that fail route origin validation against the local
  [Routinator](#rpki-validator) are rejected on import, as on britway.
- **Looking glass:** BIRD sends its sessions' routes over BMP to the
  [looking glass](shill/containers/heimdall.md#looking-glass), so it runs `treehouse`'s
  `bird-bmp`, BIRD 3 with a fix to BMP's table feed.
- **ColoClue's internal routes:** ColoClue sends routes to its members that are longer than
  /24 or /48, or carry the members' private ASNs. The ColoClue sessions accept them within
  ColoClue's registered space (`neighborSpace`); otherwise traffic to other members would take
  `94.142.240.0/21` via the Frys-IX route servers.
- **Static default:** `wan` keeps a static default route to ColoClue for anything the full table
  doesn't cover. Its gateway differs from every BGP next hop, so the `default-route` nftables
  counters (`nft list counters table inet default-route`) count exactly the traffic using it, to
  show whether it can go.
- **IPv4 block:** `145.11.157.0/24` is announced and carried as an `unreachable` static
  ([IPv4 block](../../networking.md#ipv4-block)).
- **Own address:** `estuary`'s address in the block is its mesh address
  (`mesh.estuary-vm.ams1.as211024.net`).
  - It's the preferred IPv4 source of the routes BIRD installs, so traffic `estuary` starts
    itself comes from it. Colony's NAT, the mesh tunnels, the resolver's outgoing queries and
    the bgp.tools session set their addresses explicitly and don't use it.
  - ICMP errors (traceroute hops) come from the interface the packet arrived on, like every
    router's ([Overlay addressing](../../networking.md#overlay-addressing)): ColoClue's network,
    an IXP LAN or the mesh.
- **IRR:** routes from direct peers outside their IRR prefix list are rejected. Those were
  under 1% of HE's and Cloudflare's routes, all also learned from ColoClue.

Currently disabled (`enable = false`): efero transit over FogIXP ("not working so
well lately") and the NL-ix Cloudflare sessions.

The RIPE `aut-num` policy for these sessions is generated with `ripe-aut-num`; see [RIPE
routing policy and peering records](../../networking.md#ripe-routing-policy-and-peering-records).

## RPKI validator

estuary runs [Routinator](https://routinator.docs.nlnetlabs.nl/) in
[`rpki.nix`](../../../nixos/boxes/colony/vms/estuary/rpki.nix) for the edge routers' route origin
validation.

- RTR on port 3323 listens on loopback, on the `mesh` addresses, for
  [`britway`](../../remote/britway.md)'s BIRD across the mesh, and on the `base` addresses, for
  the [looking glass](shill/containers/heimdall.md#looking-glass). The firewall lets it in only
  from the mesh and from `heimdall`.
- The web UI and API on port 8323 listen on the `base` addresses, and the firewall lets only
  `middleman` in: it publishes them at `rpki.nul.ie`, so nothing reaches Routinator's HTTP
  server except through nginx.
- Its cache is on `/persist`.
- [`portcullis`](portcullis.md#rpki-validator) runs a second one for testing, which nothing uses.

## VPNs

### L2 mesh (`mesh`)

Member alongside `river`/`stream`/`britway` (`my.vpns.l2`, the `l2mesh` module).
The mesh transport, crypto and addressing are shared fabric — see
[The AS211024 L2 mesh](../../networking.md#the-as211024-l2-mesh) in networking.md.

### WireGuard tunnels

Point-to-point tunnels terminated here as networkd `wireguard` netdevs (private
keys from agenix); each SNATs out its own interface address:

| Tunnel | Port | Prefix | Notes |
|---|---|---|---|
| `kelder` | 51820 | — | to the remote `kelder` site; kelder's public `estuary` assignment is routed over the tunnel |
| `hillcrest` | 51822 | `prefixes.hillcrest.v4` (`10.100.5.0/30`) | /32 pair, estuary `.1` ↔ remote `.2` |
| `john-valorant` | 51823 | `prefixes.john-valorant.v4` (`10.100.5.4/30`) | /32 pair, estuary `.1` ↔ remote `.2` |

## Bandwidth management

[`bandwidth.nix`](../../../nixos/boxes/colony/vms/estuary/bandwidth.nix) implements a WAN shaper: a
token-bucket filter on `wan` (outbound) and on an `ifb-wan` IFB device that ingress traffic is
mirrored into (inbound), with
[`bandwidth.py`](../../../nixos/boxes/colony/vms/estuary/bandwidth.py) as a `bandwidth-limiter`
service that watches utilisation and can adjust the configured rate. **Currently disabled** — the
file is not in estuary's `imports` (only `dns.nix`, `bgp.nix` and `rpki.nix` are), so no shaping is applied.

## Notable config files

- [`nixos/boxes/colony/vms/estuary/default.nix`](../../../nixos/boxes/colony/vms/estuary/default.nix) — system, networkd, firewall, WireGuard, mesh membership.
- [`nixos/boxes/colony/vms/estuary/bgp.nix`](../../../nixos/boxes/colony/vms/estuary/bgp.nix) — BGP sessions, prefixes and statics, as `my.bgp` options.
- [`nixos/boxes/colony/vms/estuary/rpki.nix`](../../../nixos/boxes/colony/vms/estuary/rpki.nix) — Routinator.
- [`nixos/boxes/colony/vms/estuary/dns.nix`](../../../nixos/boxes/colony/vms/estuary/dns.nix) — PowerDNS auth + recursor.
- [`nixos/boxes/colony/vms/estuary/bandwidth.nix`](../../../nixos/boxes/colony/vms/estuary/bandwidth.nix) — WAN shaper (disabled, not imported).
