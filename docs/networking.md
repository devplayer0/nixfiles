# Networking

This page describes how addressing works across the boxes: the assignment mechanism, the
per-site domains and prefixes, the home router HA pair, and the overlays/tunnels that tie the
sites together. Switch-level home topology (`jim`/`dave`/`brian`/`shytzel`, the WAN paths) lives in
[sites/home/switches.md](sites/home/switches.md).

## Network inventory

Addresses are declared in a centralised, typed network inventory in
[`nixos/inventory/`](../nixos/inventory): one file per site, plus `mesh.nix` and `tailscale.nix` for
networks that span sites. It is evaluated at the top level of the flake, outside any NixOS config,
and records network identity only. Which interface carries a network stays in the box's config.

- **`nixos.inventory.sites.<name>`** — a site's `code`, which names it in DNS (e.g. `dub1`).
- **`nixos.inventory.networks.<name>`** — a network's prefixes, site, domain, MTU, VLAN, kind and
  gateway.
  - The gateway is a host on the network (often a VIP), or a literal address for one outside the
    inventory. `gateway.ra` leaves the IPv6 gateway to router advertisements.
  - `siteDomain` names each address under its host's site code instead of one shared domain, as the
    mesh does.
- **`nixos.inventory.hosts.<name>`** — a box, VM, container, VIP or other device.
  - `onLink.<network>` is an address on a network: an IPv4 host index and an IPv6 suffix or SLAAC
    token. It takes the network's domain, MTU, prefix lengths and gateway unless it overrides them.
    A second address on one network gets a key of its own and sets `network`.
  - `routed.<name>` is a prefix routed to one of the host's own addresses (`via`).
  - `dns` has the canonical name and its aliases, and which addresses supply its A and AAAA records.
  - `parent` is the host a VM or container runs on, and `owners` the hosts a VIP floats between.
  - `mac` gets the host a DHCP reservation for its address on each home network that the
    [routers](#router-ha) serve DHCP on.
  - `kind = "device"` is for anything the flake doesn't manage, such as switches, APs and cameras.
    Devices don't get assignments.

Duplicate addresses or DNS names across hosts fail evaluation, as do references to unknown hosts or
networks. To add a box, add a `hosts.<name>` entry (named after its system) to its site's file.

DNS zones and DHCP reservations are generated from the inventory, which is passed to every module as the `inventory`
argument. `lib.my.dns.fwdRecords` renders the names in a domain, and `lib.my.dns.ptrRecords` the
addresses in a reverse zone's prefix. `visible = false` on an address keeps it out of DNS.

The routes to boxes' `routed` prefixes on the home routers and `colony` come from the inventory too:
`lib.my.networkdRoutes` renders those for the hosts on a network.

Other consumers don't read the inventory directly yet: it generates the [assignments](#assignments)
below. Moving them over is tracked in #157.

## Assignments

Every box has `nixos.systems.<name>.assignments`, an attrset of *assignments* (one per
network the box is attached to), generated from the [network inventory](#network-inventory). A box
in the inventory can't also declare them itself. The option definition (`assignmentOpts` in
[`nixos/default.nix`](../nixos/default.nix)):

- `name` (defaults to the attribute name) and `altNames` — DNS names for the assignment.
- `visible` (default `true`) — whether DNS helpers include it.
- `domain` — DNS suffix for this assignment.
- `mtu` — interface MTU (applied via the network's `linkConfig.MTUBytes`).
- `ipv4.address` / `ipv4.mask` (default 24) / `ipv4.gateway` (defaults to host 1 of the
  prefix; set explicitly to `null` when there is no gateway) / `ipv4.genPTR`.
- `ipv6.address` (nullable — an assignment can be v4-only) / `ipv6.mask` (default 64) /
  `ipv6.iid` (SLAAC static token instead of a full address) / `ipv6.gateway` / `ipv6.genPTR`.

An assignment is usually named after its network. The exceptions are at colony, where `internal` is
a box's main address and `routing` the internal IPv4 address its public one is routed to.

All assignments are aggregated into `nixos.allAssignments` — every system's, plus those of hosts
without a system of their own, such as the home routers' VIPs (`router-hi`, `router-lo`,
`router-ut`) — and passed to every module as the `allAssignments` argument, so any box can route to any other box's addresses without
hardcoding. A flake-wide assertion fails evaluation if any IPv4 or IPv6 address appears in
more than one box's assignments (a box may repeat one of its own, e.g. under a `pub` assignment
for DNS). Each box also receives its own assignments as the `assignments`
module argument.

Two pieces of machinery consume assignments:

- `lib.my.networkdAssignment` ([`lib/default.nix`](../lib/default.nix)) renders an assignment
  as a `systemd.network` network: static `address`/`gateway`, MTU, LLDP, and IPv6 RA handling
  (`IPv6AcceptRA` when there's no static gateway or a static `iid` is set, with
  `Token = static:<iid>`).
- `mkSystem` defaults `networking.hostName` to `assignments.internal.name` (falling back to
  the system name) and `networking.domain` to `assignments.internal.domain`. The shared
  `network` module sets a fallback domain of `int.nul.ie` for boxes without one.

## Box assignments

Every box's assignments (plus the routers' floating VIPs), grouped first by site
and then by assignment key. Generated from `nixos.allAssignments` by
`nix run .#update-docs-assignments`; CI keeps it current. Only the **Notes** column is hand-written —
edit prose there, never the other generated cells.

### colony

<!-- assignments: colony -->
<!-- assignments-start -->
#### `internal`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`chatterbox`](sites/colony/shill/containers/chatterbox.md) | `10.100.2.5/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::5/64` | ams1.int.nul.ie |  |
| [`colony`](sites/colony/colony.md) | `94.142.241.224/32` | `2a0e:97c0:4d2:10::2/64` | ams1.int.nul.ie |  |
| [`colony-psql`](sites/colony/shill/containers/colony-psql.md) | `10.100.2.4/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::4/64` | ams1.int.nul.ie |  |
| `enshrouded-oci` | `10.100.3.5/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::5/64` | ams1.int.nul.ie | Enshrouded OCI container on [`whale2`](sites/colony/whale2.md#game-servers); disabled |
| [`estuary`](sites/colony/estuary.md) | `94.142.240.44/24 gw 94.142.240.254` | `2a02:898:0:20::329:1/64 gw 2a02:898:0:20::1` | ams1.int.nul.ie |  |
| [`gam`](sites/colony/shill/containers/gam.md) | `10.100.2.11/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::b/64` | ams1.int.nul.ie |  |
| [`git`](sites/colony/git.md) | `94.142.241.117/32` | `2a0e:97c0:4d2:11::4/64` | ams1.int.nul.ie |  |
| `graeme-oci` | `10.100.3.8/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::8/64` | ams1.int.nul.ie | Minecraft OCI container on [`whale2`](sites/colony/whale2.md#game-servers) |
| [`heimdall`](sites/colony/shill/containers/heimdall.md) | `10.100.2.12/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::c/64` | ams1.int.nul.ie |  |
| [`jackflix`](sites/colony/shill/containers/jackflix.md) | `10.100.2.6/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::6/64` | ams1.int.nul.ie |  |
| `kevcraft-oci` | `10.100.3.6/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::6/64` | ams1.int.nul.ie | Minecraft OCI container on [`whale2`](sites/colony/whale2.md#game-servers) |
| `kinkcraft-oci` | `10.100.3.7/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::7/64` | ams1.int.nul.ie | Minecraft OCI container on [`whale2`](sites/colony/whale2.md#game-servers) |
| [`middleman`](sites/colony/shill/containers/middleman.md) | `10.100.2.2/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::2/64` | ams1.int.nul.ie |  |
| [`object`](sites/colony/shill/containers/object.md) | `10.100.2.7/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::7/64` | ams1.int.nul.ie |  |
| [`qclk`](sites/colony/shill/containers/qclk.md) | `10.100.2.10/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::a/64` | ams1.int.nul.ie |  |
| [`shill`](sites/colony/shill/README.md) | `94.142.241.225/32` | `2a0e:97c0:4d2:11::2/64` | ams1.int.nul.ie |  |
| `simpcraft-oci` | `10.100.3.3/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::3/64` | ams1.int.nul.ie | Minecraft OCI container on [`whale2`](sites/colony/whale2.md#game-servers) |
| `simpcraft-staging-oci` | `10.100.3.4/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::4/64` | ams1.int.nul.ie | Minecraft staging OCI container on [`whale2`](sites/colony/whale2.md#game-servers); disabled |
| [`toot`](sites/colony/shill/containers/toot.md) | `10.100.2.8/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::8/64` | ams1.int.nul.ie |  |
| `valheim-oci` | `10.100.3.2/24 gw 10.100.3.1` | `2a0e:97c0:4d2:13::2/64` | ams1.int.nul.ie | Valheim OCI container on [`whale2`](sites/colony/whale2.md#game-servers) |
| [`vaultwarden`](sites/colony/shill/containers/vaultwarden.md) | `10.100.2.3/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::3/64` | ams1.int.nul.ie |  |
| [`waffletail`](sites/colony/shill/containers/waffletail.md) | `10.100.2.9/24 gw 10.100.2.1` | `2a0e:97c0:4d2:12::9/64` | ams1.int.nul.ie |  |
| [`whale2`](sites/colony/whale2.md) | `94.142.241.226/32` | `2a0e:97c0:4d2:11::3/64` | ams1.int.nul.ie |  |

#### `base`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`estuary`](sites/colony/estuary.md) | `10.100.0.1/24` | `2a0e:97c0:4d2:10::1/64` | ams1.int.nul.ie |  |

#### `ctrs`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`shill`](sites/colony/shill/README.md) | `10.100.2.1/24` | `2a0e:97c0:4d2:12::1/64` | ams1.int.nul.ie |  |

#### `mesh`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`estuary`](sites/colony/estuary.md) | `145.11.157.241/28` | `2a0e:97c0:4df::1/64` | ams1.as211024.net |  |

#### `oci`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`whale2`](sites/colony/whale2.md) | `10.100.3.1/24` | `2a0e:97c0:4d2:13::1/64` | ams1.int.nul.ie |  |

#### `qclk`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`qclk`](sites/colony/shill/containers/qclk.md) | `10.100.4.1/24` | — | — |  |

#### `routing`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`colony`](sites/colony/colony.md) | `10.100.0.2/24 gw 10.100.0.1` | — | ams1.int.nul.ie |  |
| [`git`](sites/colony/git.md) | `10.100.1.4/24 gw 10.100.1.1` | — | ams1.int.nul.ie |  |
| [`shill`](sites/colony/shill/README.md) | `10.100.1.2/24 gw 10.100.1.1` | — | ams1.int.nul.ie |  |
| [`whale2`](sites/colony/whale2.md) | `10.100.1.3/24 gw 10.100.1.1` | — | ams1.int.nul.ie |  |

#### `tailscale`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`waffletail`](sites/colony/shill/containers/waffletail.md) | `100.64.0.5/32` | `fd7a:115c:a1e0::5/128` | — |  |

#### `vms`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`colony`](sites/colony/colony.md) | `10.100.1.1/24` | `2a0e:97c0:4d2:11::1/64` | ams1.int.nul.ie |  |
<!-- assignments-end -->

### home

<!-- assignments: home -->
<!-- assignments-start -->
#### `core`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`huginn`](sites/home/sfh/containers/huginn.md) | `192.168.64.22/24` | — | h.nul.ie |  |
| [`palace`](sites/home/palace.md) | `192.168.64.20/24` | — | h.nul.ie |  |
| [`river`](sites/home/river.md) | `192.168.64.1/24` | — | h.nul.ie |  |
| [`stream`](sites/home/stream.md) | `192.168.64.2/24` | — | h.nul.ie |  |
| [`unifi`](sites/home/sfh/containers/unifi.md) | `192.168.64.21/24` | — | h.nul.ie |  |

#### `hi`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`castle`](sites/home/castle.md) | `192.168.68.40/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::3:1/64` | h.nul.ie |  |
| [`cellar`](sites/home/cellar.md) | `192.168.68.80/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::4:1/64` | h.nul.ie |  |
| [`doorman`](sites/home/sfh/containers/doorman.md) | `192.168.68.105/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::5:5/64` | h.nul.ie |  |
| [`hass`](sites/home/sfh/containers/hass.md) | `192.168.68.103/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::5:3/64` | h.nul.ie |  |
| [`huginn`](sites/home/sfh/containers/huginn.md) | `192.168.68.104/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::5:4/64` | h.nul.ie |  |
| [`palace`](sites/home/palace.md) | `192.168.68.22/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::2:1/64` | h.nul.ie |  |
| [`portcullis`](sites/colony/portcullis.md) | `192.168.68.41/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::6:1/64` | h.nul.ie |  |
| [`river`](sites/home/river.md) | `192.168.68.1/22` | `2a0e:97c0:4d0:1::1/64` | h.nul.ie |  |
| `router-hi` | `192.168.71.254/22` | `2a0e:97c0:4d0:1::ffff/64` | h.nul.ie | Floating VIP shared by [`river`](sites/home/river.md) and [`stream`](sites/home/stream.md) |
| [`sfh`](sites/home/sfh/README.md) | `192.168.68.81/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::4:2/64` | h.nul.ie |  |
| [`stream`](sites/home/stream.md) | `192.168.68.2/22` | `2a0e:97c0:4d0:1::2/64` | h.nul.ie |  |
| [`unifi`](sites/home/sfh/containers/unifi.md) | `192.168.68.100/22 gw 192.168.71.254` | `2a0e:97c0:4d0:1::5:1/64` | h.nul.ie |  |

#### `lo`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`hass`](sites/home/sfh/containers/hass.md) | `192.168.72.103/21` | `2a0e:97c0:4d0:2::5:3/64` | h.nul.ie |  |
| [`river`](sites/home/river.md) | `192.168.72.1/21` | `2a0e:97c0:4d0:2::1/64` | h.nul.ie |  |
| `router-lo` | `192.168.79.254/21` | `2a0e:97c0:4d0:2::ffff/64` | h.nul.ie | Floating VIP shared by [`river`](sites/home/river.md) and [`stream`](sites/home/stream.md) |
| [`stream`](sites/home/stream.md) | `192.168.72.2/21` | `2a0e:97c0:4d0:2::2/64` | h.nul.ie |  |

#### `mesh`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`river`](sites/home/river.md) | `145.11.157.242/28` | `2a0e:97c0:4df:0:1::1/64 gw 2a0e:97c0:4df:0:2::1` | dub1.as211024.net |  |
| [`stream`](sites/home/stream.md) | `145.11.157.243/28` | `2a0e:97c0:4df:0:1::2/64 gw 2a0e:97c0:4df:0:2::1` | dub1.as211024.net |  |

#### `pub`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`castle`](sites/home/castle.md) | `145.11.157.65/32` | `2a0e:97c0:4d0:1::3:1/64` | h.nul.ie |  |
| [`cellar`](sites/home/cellar.md) | `145.11.157.67/32` | `2a0e:97c0:4d0:1::4:1/64` | h.nul.ie |  |
| [`hass`](sites/home/sfh/containers/hass.md) | `145.11.157.69/32` | `2a0e:97c0:4d0:1::5:3/64` | h.nul.ie |  |
| [`huginn`](sites/home/sfh/containers/huginn.md) | `145.11.157.70/32` | `2a0e:97c0:4d0:1::5:4/64` | h.nul.ie |  |
| [`nix-meister`](sites/home/nix-meister.md) | `145.11.157.72/32` | `2a0e:97c0:4d0:3::6/64` | h.nul.ie |  |
| [`palace`](sites/home/palace.md) | `145.11.157.66/32` | `2a0e:97c0:4d0:1::2:1/64` | h.nul.ie |  |
| [`sfh`](sites/home/sfh/README.md) | `145.11.157.68/32` | `2a0e:97c0:4d0:1::4:2/64` | h.nul.ie |  |
| [`slop-cannon`](sites/home/slop-cannon.md) | `145.11.157.73/32` | `2a0e:97c0:4d0:3::5/64` | h.nul.ie |  |
| [`unifi`](sites/home/sfh/containers/unifi.md) | `145.11.157.71/32` | `2a0e:97c0:4d0:1::5:1/64` | h.nul.ie |  |

#### `rdma`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`river`](sites/home/river.md) | `192.168.68.3/32` | — | h.nul.ie |  |

#### `untrusted`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`nix-meister`](sites/home/nix-meister.md) | `192.168.80.6/24 gw 192.168.80.254` | `2a0e:97c0:4d0:3::6/64` | h.nul.ie |  |
| [`river`](sites/home/river.md) | `192.168.80.1/24` | `2a0e:97c0:4d0:3::1/64` | h.nul.ie |  |
| `router-ut` | `192.168.80.254/24` | `2a0e:97c0:4d0:3::ffff/64` | h.nul.ie | Floating VIP shared by [`river`](sites/home/river.md) and [`stream`](sites/home/stream.md) |
| [`slop-cannon`](sites/home/slop-cannon.md) | `192.168.80.5/24 gw 192.168.80.254` | `2a0e:97c0:4d0:3::5/64` | h.nul.ie |  |
| [`stream`](sites/home/stream.md) | `192.168.80.2/24` | `2a0e:97c0:4d0:3::2/64` | h.nul.ie |  |
<!-- assignments-end -->

### remote

<!-- assignments: remote -->
<!-- assignments-start -->
#### `allhost`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`britnet`](remote/britnet.md) | `77.74.199.67/24 gw 77.74.199.1` | `2a12:ab46:5344:99::a/64 gw 2a12:ab46:5344::1` | bhx1.int.nul.ie |  |

#### `brittunnel`

| Box | IPv4 | IPv6 | Domain | Notes |
|---|---|---|---|---|
| [`britnet`](remote/britnet.md) | `10.200.0.1/24` | `fdfb:5ebf:6e84::1/64` | — |  |
<!-- assignments-end -->

## Domains

The public domain is `nul.ie` (`lib.my.c.pubDomain`). Each site has its own internal domain
(constants in [`lib/constants.nix`](../lib/constants.nix)):

| Site | Domain |
|---|---|
| colony | `ams1.int.nul.ie` |
| home | `h.nul.ie` |
| britway | `lon1.int.nul.ie` |
| britnet | `bhx1.int.nul.ie` |
| kelder | `hentai.engineer` |

The network itself uses `as211024.net` (`lib.my.c.as211024.domain`), served by `estuary` with
Hurricane Electric as secondary:

- **Routers:** a router's own address is its `mesh` assignment, from the
  [IPv4 block](#ipv4-block)'s infrastructure /28 and the mesh /64. It's named for the interface,
  as `mesh.<host>.<site>.as211024.net` (e.g. `mesh.estuary-vm.ams1.as211024.net`; the
  home mesh VIP is `mesh.dub1.as211024.net`), with A and AAAA records. The zone gets a
  subdomain for every site with a router, and `estuary` serves the reverse zones of the /24 and
  `2a0e:97c0:4df::/48` from the same assignments.
- **Upstream and IXP interfaces:** addresses in an upstream's or an IXP's space are also named
  after the interface, as `<iface>.<host>.<site>.as211024.net` (e.g.
  `wan.estuary-vm.ams1.as211024.net` for `estuary`'s ColoClue addresses and `ifog-transit.…` for
  iFog's). Their reverse DNS is set with whoever owns the addresses, where they allow it; some
  IXPs use their own names instead.
- **Website:** the apex points at `middleman`, which serves the network's geofeed (RFC 8805) at
  `https://as211024.net/geofeed.csv`. It's generated from the prefixes in
  `lib.my.c.as211024.geofeed` and each router's own IPv4 address (its mesh address), located by site (`lib.my.c.as211024.sites`). IPv6 is only located by /64 at most, so the
  mesh's routers all fall under the mesh /64's site. The RIPE `inetnum` and `inet6num` objects link to it with
  `geofeed:` (RFC 9632).

## colony

The colony box is a hosted server in Amsterdam (`ams1`); its public edge is the `estuary` VM
(`94.142.240.44`, `2a02:898:0:20::329:1`), which NATs and filters for everything behind it.
The internal prefixes (`lib.my.c.colony.prefixes`) are carved from `10.100.0.0/16` and
`2a0e:97c0:4d2:10::/60`:

| Network | IPv4 | IPv6 | Purpose |
|---|---|---|---|
| `base` | `10.100.0.0/24` | `2a0e:97c0:4d2:10::/64` | Base/management LAN (bridge on the host; estuary is `.1`) |
| `vms` | `10.100.1.0/24` | `2a0e:97c0:4d2:11::/64` | VM network (host is `.1`, hands out RAs) |
| `ctrs` | `10.100.2.0/24` | `2a0e:97c0:4d2:12::/64` | `systemd-nspawn` containers on the `shill` VM |
| `oci` | `10.100.3.0/24` | `2a0e:97c0:4d2:13::/64` | Podman/OCI workloads on the `whale2` VM |
| `qclk` | `10.100.4.0/24` | — | WireGuard endpoint instances in the `qclk` container |

On top of that: `p2pTunnels` (`10.100.5.0/24`) holds point-to-point tunnel /30s (see
[WireGuard tunnels](#wireguard-point-to-point-tunnels)); the `mesh` interface is numbered
from the [IPv4 block](#ipv4-block)'s infrastructure /28 and `2a0e:97c0:4df::/64` (see
[the L2 mesh](#the-as211024-l2-mesh)); and the
`cust` block (`10.100.100.0/24`, `2a0e:97c0:4d2:2000::/56`) plus the `vip1`/`vip2`/`vip3`
public blocks and the per-customer `mail` / `darts` / `jam` prefixes carry customer-facing
services with their own public addresses (announced by BGP, routed via the host).

This layout is expected to change: [`portcullis`](sites/colony/portcullis.md) is bare-metal edge
hardware headed for Nikhef that will take over most of `estuary`'s routing. It has no colony
assignments yet (only a home `hi` one, from being staged at home) and the replacement topology is
still being designed.

## home

The home site prefixes (`lib.my.c.home.prefixes`) come from `192.168.64.0/18` and
`2a0e:97c0:4d0::/60`, with VLAN IDs from `lib.my.c.home.vlans`:

| Network | VLAN | IPv4 | IPv6 | MTU | Purpose |
|---|---|---|---|---|---|
| `core` | — (macvlan) | `192.168.64.0/24` | — | 1500 | Router-to-router/core link |
| `hi` | 100 | `192.168.68.0/22` | `2a0e:97c0:4d0:1::/64` | 9000 | High-speed LAN (jumbo frames) |
| `lo` | 110 | `192.168.72.0/21` | `2a0e:97c0:4d0:2::/64` | 1500 | General LAN |
| `untrusted` | 120 | `192.168.80.0/24` | `2a0e:97c0:4d0:3::/64` | 1500 | Untrusted / IoT |
| `modem` | 130 (`wan`) | `192.168.0.0/24` | — | — | Virgin Media modem management (stream) |
| `ont` | 140 (`wan-pon-ont`) | `192.168.100.0/24` | — | — | Digiweb ONT management (river) |

Two more WAN-side VLANs exist: `pon-isp` (10), the ISP VLAN Digiweb delivers at the ONT and
which is trunked untranslated to river, and `wan-pon-isp` (141), reserved for a future
multi-ONT translation scheme — see
[sites/home/switches.md](sites/home/switches.md) for the fabric side.

The routers themselves (`river` = host 1, `stream` = host 2 in each prefix) are built from one
definition, [`nixos/boxes/home/routing-common`](../nixos/boxes/home/routing-common/default.nix),
parameterised by an index (`0` = river, `1` = stream) that derives per-box addresses, DHCP
pool splits, VRRP state/priority and DNS `ns` numbering.

### Router VIPs

Clients never use a router's real address: each client VLAN has a floating VIP
(`lib.my.c.home.vips`) that follows the VRRP master. The VIPs are also hosts in the
[network inventory](#network-inventory) (`router-hi`/`router-lo`/`router-ut`), so they appear in
`allAssignments` and DNS:

| Assignment | IPv4 | IPv6 |
|---|---|---|
| `router-hi` | `192.168.71.254/22` | `2a0e:97c0:4d0:1::ffff/64` |
| `router-lo` | `192.168.79.254/21` | `2a0e:97c0:4d0:2::ffff/64` |
| `router-ut` | `192.168.80.254/24` | `2a0e:97c0:4d0:3::ffff/64` |

There is also a mesh-side VIP (`mesh`): `145.11.157.244` and `2a0e:97c0:4df:0:1::ffff`,
which the other sites use as their next-hop into the home prefixes.

### Router HA

#### Switch attachments

Both routers use `lan-dave` and `lan-jim` under an RSTP bridge named `lan`. The
[failover validation](sites/home/router-failover.md) covers router, attachment and switch outages.
[`routing-common`](../nixos/boxes/home/routing-common/default.nix) owns the bridge, `mstpd` setup and
explicit port costs: `dave` is preferred at cost 10 and `jim` is redundant at cost 100. Native
`core`, the client VLANs and `river`'s Digiweb VLANs sit above this bridge. The `jim` path can reach
the ONT through the RSTP-protected connection between `jim` and `brian` without traversing `dave`.

RSTP follows the fabric topology, including failures beyond a local cable that retains carrier;
an active-backup bond using only MII monitoring would miss those failures. The guest bridge has an
explicit jumbo MTU. Root priorities and port roles across the complete fabric must agree with the
intended preference; local port costs alone do not establish a working redundant path.
On networkd configuration events, the dispatcher inspects the current bridge ports and applies
the costs through `mstpctl`, retrying until the daemon has registered each port. The daemon's
configuration hook reapplies them on restart or reload. The shared DHCPv4 service
waits for IPv4 readiness on the client interfaces and retries delayed startup without exhausting
systemd's start limit.

`river` keeps its NVMe/RDMA traffic on a separate VF, outside the bridge; see
[river](sites/home/river.md#storage). The physical fabric is documented in
[switches.md](sites/home/switches.md).

#### VRRP

[`routing-common/keepalived.nix`](../nixos/boxes/home/routing-common/keepalived.nix) defines separate
v4/v6 instances (router IDs 51/52) on `lan-core`. Index 0 (`river`) starts as `MASTER`, priorities
are `255 - index`, and track scripts demote a router whose WAN checks fail. All VIPs of an address
family move together.

#### Client gateway and DNS

`kea` hands out `vips.<vlan>.v4` as both `routers` and `domain-name-servers`, with the two routers
serving disjoint pool halves. `radvd` advertises the v6 VIP as RDNSS (`untrusted` gets Cloudflare)
and keepalived's `notify_master`/`notify_backup` hooks ensure that only the master sends RAs.

Statically-addressed boxes (the servers on `hi`) don't run DHCP, so they'd otherwise learn a
resolver only from the v6 RA RDNSS — which vanishes when v6 is disabled, taking DNS with it. They
instead anchor DNS on the VIPs via the shared `lib.my.c.home.vlanDns "<vlan>"` fragment, which sets
`DNS` to `vips.<vlan>.{v4,v6}` and `Domains` to the advertised search list; the always-present
static v4 VIP keeps resolution working even with v6 down.

#### Untrusted clients

Clients on the `untrusted` VLAN get what the Internet gets, at home, at colony and on the other
routers, and nothing more.

- `forward-early` sends new connections from `lan-untrusted` to `untrusted-internal`:
  - Port forwards (`ct status dnat`) and what `filter-routing` lets in from the Internet go
    through, such as [`doorman`](sites/home/sfh/containers/doorman.md#ingress) and SSH to boxes
    with a [public address](#public-addresses-on-boxes).
  - It rejects everything in `lib.my.c.internalNets` (private, CGNAT (Tailscale), link-local,
    multicast and reserved IPv4, and IPv6 ULA / link-local / multicast), even ICMP, which
    `forward` would otherwise let through. ICMP to the rest is left to `forward`, as for the
    Internet, and anything else to home's IPv6 /48 is rejected.
- `filter-untrusted` then accepts `wan` and `mesh` (IPv6 Internet transit and colony), the same
  port forwards and `filter-routing`, and rejects the rest.
- **Across the mesh:** `lib.my.c.as211024.trusted`, the sources the routers trust there, leaves out
  `untrusted`'s prefixes. `britway` forwards all of home's IPv6 /48 out to the Internet anyway,
  as home's IPv6 default route crosses it. `estuary` treats `untrusted` traffic to colony as it does the
  Internet's, through its `filter-routing`; middleman's internal-only locations don't admit it
  either.
- Replies to connections from `hi` and `lo` are allowed, so trusted boxes can still reach
  `untrusted` hosts. From outside, only SSH to boxes with a
  [public address](#public-addresses-on-boxes) gets in.
- Traffic to the routers themselves goes through the same `input` rules as `wan`.
- **`slop-broker`:** `slop-cannon` may also reach SSH on `palace`, to make requests to
  [`slop-broker`](../slop-broker.md).
- Clients on `untrusted` share layer 2 with each other; the routers can't filter that.
- [`slop-cannon`](sites/home/slop-cannon.md) and [`nix-meister`](sites/home/nix-meister.md) use
  static addresses on the `untrusted` VLAN.

#### DNS binding

`pdns-recursor` binds the VIPs directly; see
[`routing-common/dns.nix`](../nixos/boxes/home/routing-common/dns.nix). The
`net.ipv4.ip_nonlocal_bind` / `net.ipv6.ip_nonlocal_bind` settings let the backup listen before it
owns the addresses, so failover does not depend on client resolver timeouts. The recursor forwards
the site's zones to authoritative PowerDNS on `127.0.0.1:5353`. The generated
[DNS reference](reference/dns.md) lists the live forward and reverse records; the authoritative
servers allow its AXFRs from the shared internal prefixes and the colony site's egress address.

The routers are also the primaries for the public home IPv6 reverse zone
(`0.d.4.0.0.c.7.9.e.0.a.2.ip6.arpa`): [`estuary`](sites/colony/estuary.md#authoritative)
transfers it over the mesh and HE takes it from there.

#### `wan-online.target`

This shared, initially inert systemd target means "the public IPv4 WAN route is up".
`routing-common` only declares it: `stream` gates it on a oneshot that waits for the DHCP default
route on `wan`, while `river`'s `pppd` hooks start and stop it. Consumers such as `ipsec` attach with
`wantedBy` + `partOf` + `after`, never `requires`/`wants`, so they cannot pull the target in early
and they reload on WAN flap.

DDNS starts when this WAN gate opens, after the local authoritative server and recursor.
Its five-minute timer retries failed updates and refreshes the public records; timer and manual
starts skip the update while the WAN gate is inactive, without activating it. `river` also
updates immediately after PPPoE reconnects. `doas systemctl start ddns-update.service` retries
immediately once connectivity is available.

### WAN paths (summary)

#### `river`

The VM on `palace` runs Digiweb PPPoE directly on VLAN 10 (`vlans.pon-isp`), trunked untranslated
over its RSTP `lan` bridge. `dave` is the normal carrying path; `jim` provides the redundant path.
The VLAN interface is named `wan-pon-isp`; VLAN ID 141 with that name is reserved for a future
translation scheme. MTU 1508 preserves a 1500-byte PPP session, IPCP
requests the static address, and the `pppd` hooks own `wan-online.target`. The static address
also carries the `http` and `https` forwards to
[`doorman`](sites/home/sfh/containers/doorman.md#ingress). `wan-pon-ont` (VLAN 140)
reaches the ONT management subnet at `192.168.100.0/24`, where `river` takes `.100`.

#### `stream`

The bare-metal backup uses DHCP from the Virgin Media modem on `wan` (VLAN 130), keeps a static
`192.168.0.100/24` management address beside the public lease, and applies CAKE shaping through
`wan-ifb`.

The full fabric story — which switch port carries what, why VLAN 10 is trunked untranslated,
and the multi-ONT plan — is in [sites/home/switches.md](sites/home/switches.md); the
`my.homeRouter.dns.wanSkipBroadcasts` option lets each box tell `routing-common` about subnets
sharing its WAN interface.

## The AS211024 L2 mesh

The edge routers are joined by a layer-2 mesh, defined once as `nixos.vpns.l2.mesh` in
[`nixos/boxes/colony/vms/estuary/default.nix`](../nixos/boxes/colony/vms/estuary/default.nix)
and realised on each member by the [`l2mesh` module](../nixos/modules/l2mesh.nix):

### Members

`estuary`, `river`, `stream` and `britway` peer on their public addresses.

### Transport

VXLAN (VNI 211024, UDP port 4789) uses static per-peer FDB entries and UDP-encapsulated IPsec in
Libreswan transport mode. It authenticates without encryption by default; `security.encrypt`
switches ESP from `null-sha256` to AES-GCM. The shared `l2mesh/mesh.key` PSK is expanded into
`/run/l2mesh.secrets` when `ipsec` starts.

### ESP throughput

ESP is the mesh's throughput limit rather than VXLAN — encapsulation is close to free, and on a
small box the crypto is what costs. The kernel processes a single SA on a single core, so per-peer
throughput is capped by one core however many the box has. That limit binds per peer rather than
per box, so a router spreads naturally across its peers.

Two things follow for configuration:

- The `esp4_offload` / `esp6_offload` modules provide GSO/GRO batching for ESP and are **not**
  autoloaded when an SA is created. The [`l2mesh` module](../nixos/modules/l2mesh.nix) loads the
  one matching each secured mesh's underlay family; without them throughput is around a third
  lower, for more CPU.
- `security.encrypt = false` does not save CPU on hardware with AES-NI — it measured slower than
  AES-GCM. GCM resolves to a single fused accelerated implementation, while the authenticate-only
  path falls back to a generic `authenc(hmac(sha256),ecb(cipher_null))` composition.

#### NIC crypto offload

No mesh uses it, and the `esp4_offload` / `esp6_offload` modules above are unrelated to it — those
are software GSO/GRO batching. Hardware ESP offload is a separate XFRM feature that Libreswan only
requests for connections setting `nic-offload=yes`, which the
[`l2mesh` module](../nixos/modules/l2mesh.nix) does not.

[`portcullis`](sites/colony/portcullis.md)'s 82599ES ports advertise `esp-hw-offload` and the
offload does work, but not for anything the meshes could use. Measured on the box by installing
SAs directly with `ip xfrm` and watching `ixgbe`'s `tx_ipsec` counter:

| SA | Result |
|---|---|
| `et10g-0`, transport, AES-GCM-128 | offload active — `mode crypto` against the physical port |
| `et10g-0`, transport, AES-GCM-256 | rejected: *"IPsec hw offload only supports keys up to 128 bits with a 32 bit salt"* |
| `et10g-0`, **tunnel** mode | rejected: *"Unsupported mode for ipsec offload"* |
| `lan-hi` (a VLAN on `et10g-0`) | **accepted with the offload silently dropped** — software crypto |
| `et2g5-0` (I226-V) | accepted, offload silently dropped — `igc` has none |

Two traps are worth knowing. Binding an SA to a device that cannot offload is **not** an error:
`xfrm_dev_state_add` returns success having cleared the device, so the SA looks fine and quietly
runs in software. And a VLAN interface never offloads — it carries no `xfrmdev_ops`, and
`esp-hw-offload` reads `off [fixed]` on it even when its parent supports the feature.

The second trap is the decisive one here. Even with the offload genuinely active against
`et10g-0`, driving traffic through the SA left `tx_ipsec` at zero, because the packets egress
`lan-hi` and the kernel only offloads when the SA's device matches the egress device. Every address
`portcullis` holds is on a VLAN, so an SA would have to be bound to an untagged physical port to
see the hardware at all.

So adopting it would mean dropping to a 128-bit key to suit one NIC family, keeping the underlay
off VLANs, and forgoing `udpEncapsulation` — `xfrm_dev_offload_ok` refuses any SA carrying
`encap`. That is not a trade worth making for a mesh that has to run across boxes with no offload
at all.

#### pcrypt

`pcrypt` parallelises an SA's crypto across cores via padata and does lift the per-SA ceiling. It
is not enabled on any box here, and is recorded as an option rather than a recommendation:

- It cannot be named in the SA — `ip xfrm` and the kernel both validate AEAD names against a fixed
  list. It is engaged instead by registering a `pcrypt(...)`-wrapped instance under the standard
  algorithm name at a higher priority, over `NETLINK_CRYPTO` (`CONFIG_CRYPTO_USER`). `crconf` is
  the usual tool for that and is not packaged in nixpkgs.
- The registration is global: it redirects every user of that algorithm on the box, not just the
  mesh, and would have to run before `ipsec` starts.
- A single-threaded submit path remains, so it does not scale with core count, and it trades
  latency and packet ordering for throughput.

### Overlay addressing

The overlay uses the [IPv4 block](#ipv4-block)'s infrastructure /28 (`145.11.157.240/28`) and
`2a0e:97c0:4df::/64`, so every router's mesh address is public and is its own address. Each
router holds host `<n>` of the /28: `estuary` `.241`, `river` `.242`, `stream` `.243` and
`britway` `.245`, with the home VIP on `.244`. Interface MTU is calculated from the physical MTU
minus VXLAN/UDP/IPsec overhead.

- **Replies:** only `estuary` announces the /24, so the other routers send traffic from the /28
  back over the mesh to `estuary` instead of out of their own upstream, which would drop it (and
  the home routers would masquerade it). `lib.my.c.as211024.meshReplyRouting` adds two policy
  rules for the /28 on their mesh interface: `main` without its default route, then the
  `mesh` table, whose default is `estuary`.
- **Traceroute:** every router sends ICMP errors from the address of the interface the packet
  arrived on (`icmp_errors_use_inbound_ifaddr`), as carriers do, so a hop over the mesh shows the
  router's mesh address. IPv6 has no such setting.

### Routing

The home routers route colony prefixes via `estuary` and Tailscale prefixes via `britway`;
`estuary` and `britway` route home prefixes through the home mesh VIP. The home IPv6 default
route also crosses the mesh through `britway`, which is why the recursor pins its upstreams to IPv4
as noted in [`routing-common/dns.nix`](../nixos/boxes/home/routing-common/dns.nix). The `nftTrust`
snippet in `lib.my.c.as211024` admits trusted colony, home, mesh and Tailscale prefixes at the edge
firewalls.

[iBGP](#ibgp-over-the-mesh) between all four routers carries these routes; there are no static
routes between sites behind it. Cross-site traffic stops for the few seconds BIRD takes to
re-establish its sessions after a restart.

### Changing the mesh

Deploys from home reach colony and `britway` over IPv6, and home IPv6 leaves through `britway`
over the mesh. A change that takes the mesh down (such as renaming its interface) drops the
deploy's connection midway, so magic rollback can't be relied on. Stage it with `--boot` and
reboot, or switch and clean up locally on each router.

### Spoofed sources

Because `nftTrust` accepts mesh traffic by source address, a packet from outside claiming one of our
own sources must not be forwarded onto the mesh. `nftAntiSpoof` (also in `lib.my.c.as211024`) adds
an `anti-spoof` forward chain, ahead of the main `forward` chain, that matches `own` (the
aggregates and the private colony, home and Tailscale IPv6 prefixes) arriving on each router's
external interfaces and leaving on `mesh`:

- `estuary`: `wan`, the IXPs and `ifog-transit`;
- `britway`: `veth0`;
- `river` and `stream`: `wan`.

Our own sources do legitimately arrive from outside when they're headed elsewhere. Home IPv6
leaves through `britway`, so home clients reach colony services over the Internet and `estuary`'s
transit. Only traffic towards the mesh is matched.

Tailscale's IPv4 prefix is left out, as other networks' routers also use that shared space. For
now the chain only counts matches (`nft list chain inet filter anti-spoof`) and logs them, at most
ten a minute, to the kernel log (`journalctl -k --grep anti-spoof`). It will drop them once the
counters show nothing legitimate arrives that way.

## BGP

Both edge routers speak BGP as AS211024. The home routers run `my.bgp` too, but only for
[iBGP](#ibgp-over-the-mesh). `my.bgp` runs BIRD 3 by default (as on `estuary`);
`britway` stays on BIRD 2 until BIRD 3 is shown to fit a full table in its 2 GiB. It runs
`treehouse`'s `bird2-bmp`, BIRD 2 with a fix to BMP's table feed.

- **`my.bgp`:** [`nixos/modules/bgp`](../nixos/modules/bgp) generates the BIRD config
  from structured options. `britway`, `estuary` and the home routers use it.
  - **Sessions:** each has a role (`upstream`, `peer`, `routeServer` or `collector`), which sets
    its import policy and local preference. The [iBGP sessions](#ibgp-over-the-mesh) are generated
    separately. BIRD descriptions are generated from the session's `label`, its `ixp` and, for
    single-family sessions, the family. A neighbor reached over both families goes in `neighbors`
    with its `addresses`, which become one session per address.
  - **Prefixes:** our own, each with where it's announced. They, and anything within them, are
    never accepted from outside.
    - `announce` sends one to external sessions exactly as listed, either to all of them or only
      to named networks (`announceTo`, matching sessions' `network`).
    - `ibgp` sends one to our other routers. A prefix with only `ibgp` is internal.
  - **Statics:** routes via an interface or gateway, or `unreachable` for an aggregate whose
    unused addresses should be dropped rather than follow the default route.
  - **Import filters:** external sessions also reject bogon prefixes (private, reserved and
    documentation ranges, and IPv6 outside `2000::/3`), IPv4 outside /8-/24 and IPv6 outside
    /16-/48, and empty, over-long or bogon-ASN paths. `import keep filtered` keeps rejected
    routes visible in `birdc show route filtered`. Per session:
    - `stripAsns` removes ASNs a neighbor puts in every path (Vultr's private ones) before the
      checks.
    - `neighborSpace` accepts the neighbor's internal routes within its own address space at
      any length and with private ASNs (ColoClue's routes to its members).
  - **Our own AS in a path:** BIRD normally drops such routes on arrival, before any filter.
    With `allowLocalAs` (`estuary` and `britway`) the sessions take them in and the import filter
    rejects them, so they're kept as filtered: how others route to our prefixes, in
    `show route filtered` and in `treehouse`. A path through us is never used, since it's a loop
    or deliberately poisoned.
  - **RPKI:** when validators are set, routes that fail route origin validation are rejected, and
    each session keeps an `import table` so the filter re-runs when the validated data changes.
  - **BIRD versions:** the build parses the generated config with both BIRD 2 and BIRD 3.
  - **BMP:** `bmp` sends the routes BIRD's sessions receive, as received and as accepted, to the
    [`treehouse` looking glass](sites/colony/shill/containers/heimdall.md#looking-glass).
    `bmp.sessions` lists the sessions in the order BIRD's config has them, for its configuration,
    with the AS-set of those checked against IRR. `bmp.probe` runs `treehouse`'s probe agent,
    for traceroute and ping from the router, which only the station may reach.
    A full table only arrives whole with a patched BIRD, so with `bmp` on, `package` defaults to
    `treehouse`'s `bird-bmp` (BIRD 3), as on `estuary`; `britway` sets `bird2-bmp`.
  - **Checking a change:** `bird-config --diff <rev> estuary britway` shows what it does to the
    generated config.
  - **Layout:** `options.nix` declares the options and `bird.nix` writes the config from them,
    using the session roles and BIRD expression helpers in `util.nix`. `irr.nix` handles the IRR
    prefix lists and `rpsl.nix` the RIPE policy.
  - **Shared pieces:** our aggregates are in `lib.my.c.as211024.aggregates`, and
    [`lib/bgp.nix`](../lib/bgp.nix) (`lib.my.bgp`) has session helpers, the iBGP settings for our
    mesh, the bgp.tools collector session and the mesh statics both edges carry.
  - **Import limits:** upstreams warn above a full table with room to grow. Peers and route
    servers restart when they exceed their limit: by default the network's PeeringDB value plus
    a fifth, since several send close to it.
  - **IRR prefix lists:** peer sessions check routes against the prefix list built from the
    neighbor's AS-set (with more-specifics up to the length limits). `bird-irr` fetches them
    with `bgpq4` shortly after boot and then every 6 hours into `/var/lib/bird-irr`, and reloads
    BIRD only when a list changes and still parses. Only its timer starts it, so a deploy's
    switch doesn't run a fetch whose reload could overlap the switch's own BIRD reconfigure. A failed fetch keeps the last list, as does one that
    shrinks to less than half (likely a partial answer; delete the file to accept it). Until the
    first fetch, the network's routes match nothing. A session's `irr` either rejects routes
    outside its list or only tags them.
  - **PeeringDB data:** [`lib/peeringdb.toml`](../lib/peeringdb.toml) holds each peer and route
    server network's name, IRR AS-set and max-prefix values. Refresh it with `update-bgp-peers`
    and review the diff; override a value in the session's
    options rather than editing the file.

### IPv4 block

`145.11.157.0/24` (`lib.my.c.as211024.aggregates.v4`) is legacy space held by us and sponsored
by ColoClue. Bringing it into use is tracked in
[#35](https://git.nul.ie/dev/nixfiles/issues/35).

- **Sub-blocks** (`lib.my.c.as211024.blocks.v4`), aligned so each can grow into its neighbour:

  | Block | Use |
  |---|---|
  | `145.11.157.0/26` | colony |
  | `145.11.157.64/27` | home (the next /27 is kept free) |
  | `145.11.157.240/28` | infrastructure: the routers' own addresses |

- **Origination:** `estuary` announces the /24 and carries it as an `unreachable` static,
  installed in the kernel, so addresses without a more specific route are dropped there.
- **Reverse DNS:** `estuary` serves `157.11.145.in-addr.arpa` (Hurricane Electric as
  secondary), with PTRs for every `mesh` and `pub` assignment in the block.

### Public addresses on boxes

A box gets a public IPv4 address as a routed /32 rather than an address on a shared network, so
it keeps its private address and default gateway.

- **Declaration:** `routed.pub` on the box's inventory entry: an IPv4 /32 in its site's block, via
  its address on `hi` or `untrusted`. The box's own name gets it and the box's existing public
  IPv6 address. The `public` helper in
  [`nixos/inventory/home.nix`](../nixos/inventory/home.nix) sets this up, and it becomes the box's
  `pub` assignment.
- **Boxes:** see the [assignment tables](#home) for their addresses.
  - On `hi`: `castle`, `palace`, `palace`'s VMs `cellar` and `sfh`, and `sfh`'s containers
    `hass`, `huginn` and `unifi`.
  - On `untrusted`: `palace`'s VMs `nix-meister` and `slop-cannon`. Only inbound SSH is
    opened; they're still kept to the Internet otherwise (see
    [Untrusted clients](#untrusted-clients)).
- **On the box:** the shared `network` module puts the address on a `dummy` interface named
  `pub`. Connections the box makes still leave from its private address (NATed). Replies to
  connections made to the public address leave from it.
- **Home routers:** `lib.my.networkdRoutes` turns every prefix routed to a home box into a route
  via the box's `hi` or `untrusted` address; the rest of the /27 is `unreachable`. The routers
  announce the /27 over [iBGP](#ibgp-over-the-mesh), and `estuary` forwards it over the mesh. Traffic from the /27
  goes back the same way (`meshReplyRouting`), not out of the home WANs.
- **Firewall:** inbound connections are filtered on the home routers like those to other home
  addresses (`routing-tcp`, also for `lan-untrusted`): SSH to every box with a public address,
  over IPv4 and IPv6. `estuary` lets new flows from the /27 out to its upstream and the IXPs, and
  clamps the MSS of SYNs leaving on `mesh`.
- **DNS:** the box's name (e.g. `castle.h.nul.ie`) has the public A record. Its other
  assignments are named for their network (e.g. `hi.castle.h.nul.ie`), for traffic that should
  stay on the LAN rather than go through the router.

### BGP communities

Routes carry large communities under 211024. Any we receive from outside are stripped first, so
only ours mean anything.

| Community | Set when | Meaning |
|---|---|---|
| `211024:1:1` | Imported | Learned from an upstream |
| `211024:1:2` | Imported | Learned from an IXP route server |
| `211024:1:3` | Imported | Learned from a direct peer |
| `211024:1:4` | Imported | Learned over iBGP from another of our routers |
| `211024:2:<site>` | Originated | Our prefix, originated at the site numbered in `lib.my.c.as211024.bgpSites` |
| `211024:3:1` | Imported | Outside the neighbor's IRR prefix list, on a session that tags rather than rejects |

Prefixes go out to external sessions only when they're both listed as announced and carry an
origin community. Routes learned over iBGP keep the originating router's, so an edge router
passes on our prefixes originated elsewhere, and withdraws them when it loses the iBGP routes.

### iBGP over the mesh

The routers listed in `lib.my.c.as211024.ibgp` run full-mesh iBGP with each other over the
mesh, which carries all the routes between sites (follow-ups are tracked in
[#149](https://git.nul.ie/dev/nixfiles/issues/149)).

- **Sessions:** one per family with each router in `my.bgp.ibgp.peers` (`ibgp4_<peer>`,
  `ibgp6_<peer>`), directly connected, with BGP allowed in from the peer's addresses on its
  interface.
- **Failure detection:** BFD (`ibgp.bfd`) drops a session within a few seconds of a peer going
  quiet, and a shorter hold time (`ibgp.holdTime`) covers a peer without BFD. Otherwise only
  BGP's hold timer would notice, after several minutes, since the `mesh` interface stays up
  when the far end goes away.
- **Our mesh:** the module knows nothing about it. `lib.my.bgp.meshIbgp` gives a router its
  peers (the other routers in `lib.my.c.as211024.ibgp`, at their `mesh` addresses), its own
  address and the space it accepts. A point-to-point mesh would only change this helper.
  - The home routers pass `exclude` to leave each other out: they announce the same prefixes,
    and each reaches the home networks directly.
- **Announced:** only the prefixes in `my.bgp.prefixes` with `ibgp`, each from a static, with
  our own mesh address as next hop (or `ibgp.nextHop`).
  - The home routers both announce the home prefixes with the mesh VIP as next hop, so traffic
    follows keepalived to whichever is master.
  - The edge routers have no static for the home /48, so `britway` announces it externally only
    while it has the route from a home router.
  - Colony's IPv6 /48 goes to the other routers so that they reach colony over the mesh. Arriving
    at `estuary` from the Internet instead, new connections would only get through to public
    services. `britway` doesn't announce it externally.
- **Accepted:** only routes within `ibgp.accept` (for our mesh, `own` and Tailscale's IPv4
  prefix), less any in `ibgp.ignore` (prefixes the router reaches some other way), tagged
  `211024:1:4`. They're installed in the kernel at BIRD's metric, and are left out of the
  bgp.tools feed along with the prefixes announced only over iBGP.

| Router | Announces |
|---|---|
| `estuary` | colony's private IPv4 (`10.100.0.0/16`) and IPv6 /48 |
| `britway` | Tailscale (IPv4 and IPv6) |
| `river`, `stream` | home's private IPv4 (`192.168.64.0/18`), public IPv4 /27 and IPv6 /48, via the mesh VIP |

### Inspecting BIRD

Run `birdc` as root (`doas birdc ...`) on a router. Quote commands containing `(`, `[` or `*`
for the shell, e.g. `doas birdc 'show route where bgp_large_community ~ [(211024, 1, 4)]'`.
Add `count` to any `show route` to get totals instead of routes, and `all` to see each route's
attributes, including its communities.

- **Sessions:**

  | Command | Shows |
  |---|---|
  | `show protocols` | Every session and its state; `Established` is up |
  | `show protocols all <name>` | One session in detail: description, timers, route counts against `import limit` |
  | `show bfd sessions` | BFD with each iBGP peer; `Down` for a peer without BFD |

- **Routes:**

  | Command | Shows |
  |---|---|
  | `show route for <address> all` | Every route to an address, the best marked `*`, with attributes |
  | `show route for <address> primary` | Only the best route |
  | `show route protocol <name>` | Routes accepted from a session |
  | `show route filtered protocol <name>` | Routes a session's import filter rejected (kept by `import keep filtered`) |
  | `show route export <name>` | What we announce on a session |
  | `show route noexport <name>` | What the session's export filter holds back |

- **By [community](#bgp-communities):**

  | Command | Shows |
  |---|---|
  | `show route where bgp_large_community ~ [(211024, 1, 4)]` | Routes learned over iBGP |
  | `show route where bgp_large_community ~ [(211024, 1, 2)] count` | How many routes came from IXP route servers (`1:1` upstreams, `1:3` peers) |
  | `show route where bgp_large_community ~ [(211024, 2, *)]` | Our own prefixes, wherever they were originated |
  | `show route where bgp_large_community ~ [(211024, 2, <site>)]` | Our prefixes originated at one site |
  | `show route where bgp_large_community ~ [(211024, 3, 1)]` | Routes outside the neighbor's IRR prefix list, from sessions that tag rather than reject |

- **RPKI:**

  | Command | Shows |
  |---|---|
  | `show protocols rpki_<validator>` | Whether the RTR connection to a validator is up |
  | `show route table rpki4 count` | How many ROAs are loaded (`rpki6` for IPv6) |
  | `eval roa_check(rpki4, <prefix>, <asn>)` | A prefix and origin's validity: `0` unknown, `1` valid, `2` invalid |
  | `show route where rpki_invalid()` | Routes that fail validation |

- **Config and kernel:**
  - `configure check` parses `/etc/bird/bird.conf` without loading it.
  - `reload in <name>` re-runs a session's import filter: over its import table where it keeps
    one (with RPKI), otherwise by asking the neighbor to send its routes again.
  - The routes BIRD put in the kernel are `proto bird` in `ip route` (iBGP ones at metric 32).

### RIPE routing policy and peering records

The routing policy in the RIPE `aut-num` object for AS211024 is generated from the BGP sessions:
`ripe-aut-num --diff` compares it with the live object, and `ripe-aut-num` prints the whole
object to paste into an update.

- **Groups:** networks are listed under the upstream, direct-peering and IXP remarks by their
  sessions' roles, named by each session's `network`.
- **Imports:** upstreams `accept ANY`; peers and route servers accept their AS-set (`asSet`,
  from PeeringDB unless set on the session). Exports announce `AS211024:AS-DEVPLAYER0`.
- **Private ASNs:** a session's `publicAsn` gives the ASN to list (Vultr's sessions use 64515,
  but it's registered as AS20473).
- **Overrides:** `lib.my.c.as211024.autNumOverrides` adds or replaces a network's entry, or drops
  it, for networks without a session in `my.bgp`.
- **Other attributes** (contacts, maintainers) come from the live object unchanged.

The generated policy keeps plain `import` / `export` attributes for IPv4 unicast and adds
`mp-import` / `mp-export` with `afi ipv6.unicast` for IPv6. For example, when the same policy
applies to both families:

```rpsl
import:    from AS56393 accept AS-FRYS-IX-CONNECTED
export:    to AS56393 announce AS211024:AS-DEVPLAYER0
mp-import: afi ipv6.unicast from AS56393 accept AS-FRYS-IX-CONNECTED
mp-export: afi ipv6.unicast to AS56393 announce AS211024:AS-DEVPLAYER0
```

`mp-*` means multiprotocol and can describe one or several address families. Keeping the IPv4
policy in the original attributes preserves compatibility with older or custom readers that
ignore `mp-*`, without overlapping the two policies. Use only the IPv6 pair for IPv6-only
peering. Address families describe the routes exchanged, independently of the BGP session's
transport address. See [RFC 4012](https://www.rfc-editor.org/rfc/rfc4012.html#section-2).

To update the policy, find `AS211024` in the [RIPE Database](https://apps.db.ripe.net/db-web-ui/query),
select **Update**, authenticate through `devplayer0-mnt`, replace the object with the output of
`ripe-aut-num` and submit. Check the success response and query the object again to confirm the result.
These registry entries document policy; they do not configure BIRD.

For a new peering, also check the prefix authorisations and connection records:

- **IRR:** `AS211024:AS-DEVPLAYER0` lists the originating ASNs; `route` / `route6` objects associate
  announced prefixes with their origin ASN. Prefix-filter generators can expand the AS-set and
  route objects independently of the `aut-num` import/export policy.
- **RPKI:** ROAs authorise AS211024 to originate the announced prefixes and lengths. Existing
  correct ROAs and route objects need no change just because a new IXP is added; the route-server
  ASN does not become the origin. The assigned peering-LAN address is an interface address, not
  a prefix to originate or create a ROA for.
- **PeeringDB:** record the exchange connection and assigned peering addresses.
- **BGP:** verify that both route servers accept and propagate the intended exports, as well as
  establishing sessions.

### `estuary`

The colony edge takes a full table from ColoClue, IPv6 transit from iFog and Hurricane Electric,
and peers through the Clue-IX, Frys-IX, NL-ix and FogIXP route servers. It also has direct and monitoring
sessions; the complete peer table and originated routes live in [estuary.md](sites/colony/estuary.md#bgp).

### `britway`

The London edge uses secret-backed MD5 authentication for Vultr transit (AS64515), connects to
`bgp.tools`, and originates the internal, colony and home IPv6 prefixes. See
[britway.md](remote/britway.md) for its box-specific routing detail.

## WireGuard point-to-point tunnels

Separate from the mesh, a few boxes run their own WireGuard (private keys in per-box secrets):

- **estuary** terminates point-to-point tunnels to `kelder`, `hillcrest` and `john-valorant`,
  addressed out of `p2pTunnels` — see
  [estuary.md](sites/colony/estuary.md#wireguard-tunnels) for the per-tunnel ports and prefixes.
- **`qclk`** (container on `shill`) runs its own WireGuard on port 51821 out of `10.100.4.0/24`
  — see [qclk.md](sites/colony/shill/containers/qclk.md).
- **`britnet`** hosts a road-warrior WireGuard VPN on port 51820 serving `10.200.0.0/24` /
  `fdfb:5ebf:6e84::/64` — see [britnet.md](remote/britnet.md).

## Tailscale / headscale

Tailscale runs against a self-hosted **headscale** control plane on britway at `https://hs.nul.ie`
(OIDC, MagicDNS, split DNS — see [britway.md](remote/britway.md)). The tailnet prefixes are
`100.64.0.0/10` / `fd7a:115c:a1e0::/48`.

Notable nodes:

- **waffletail** (container on `shill`) — the colony subnet router: advertises the colony
  prefixes, acts as an exit node, and SNATs tailnet traffic into the colony networks.
- **britway** — advertises the home prefixes (routed via the mesh) and is also an exit node.
- Other boxes join with the shared `tailscale-auth.key` auth-key secret.
