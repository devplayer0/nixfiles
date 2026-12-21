# castle

The home workstation / gaming desktop. Diskless-style: it netboots from `river` and keeps its
root storage on NVMe-oF volumes from `cellar`.

- **Source:** [`nixos/boxes/home/castle/`](../../../nixos/boxes/home/castle) (`default.nix`)
- **Host:** physical
- **nixpkgs:** `mine`

## Hardware

| Component | Inventory |
|---|---|
| Platform | ASUS ProArt X670E-CREATOR WIFI |
| CPU | AMD Ryzen 9 7950X (16 cores / 32 threads) |
| Memory | 64 GiB |
| Graphics | Integrated AMD Radeon graphics |
| Network | Mellanox ConnectX-4 100G, Aquantia AQC113CS 10G, Intel I225-V 2.5G and MediaTek MT7922 Wi-Fi 6E controllers |
| System storage | No local root disk; the box netboots and uses the SPDK NVMe-oF namespace exported by `cellar` |

## Role

### Desktop

The AMD desktop runs the GUI stack (`my.gui.enable`, Sway/Wayland via home-manager), low-latency
PipeWire, Bluetooth and Thunderbolt. Local `libvirtd`/`virt-manager` and the IOMMU are enabled, but
the box has no VFIO or GPU-passthrough configuration.

`my.agents.antigravity.enable` installs Google's `agy` CLI for local checkouts; it asks for a
Google sign-in on first run.

### Netboot

With `my.netboot.client.enable`, the firmware iPXE-boots from the 2.5G NIC. Kea matches
`et2.5g`'s MAC and directs it to `boot.h.nul.ie` on [`river`](river.md).

### NVMe-oF root

`/nix`, `/persist` and `/home` are `/dev/nvmeof/*` LVs in `cellar`'s
`nqn.2016-06.io.spdk:castle` namespace (`my.nvme.boot`, RDMA). The initrd brings
up `et100g`/`lan-hi` with `roceBootModules`; the running network keeps
`KeepConfiguration=static` so networkd does not drop the storage address. The root filesystem is a
size-limited tmpfs (`my.tmproot`).

**Surviving suspend.** `mlx5` deletes the ConnectX's RDMA device on suspend, and `nvme-rdma` then
deletes every controller on it for good. So castle also connects over NVMe/TCP
(`my.nvme.boot.tcpFallback`):

- Native NVMe multipath joins the RDMA and TCP paths into one disk. `cellar` reports RDMA as
  ANA-optimised and TCP as non-optimised, so I/O uses RDMA while it's there.
- On suspend the RDMA path goes and I/O carries on over TCP, which rides on `et100g` and reconnects
  after resume. Both paths retry forever (`--ctrl-loss-tmo -1`).
- `nvme-boot-paths.service` connects any missing path. A udev rule starts it whenever an RDMA
  device appears, as on resume, and it runs from `/nix` over the TCP path.
- Check the paths with `nvme list-subsys`.

### Other configuration

Both firewalls are disabled on this trusted `hi` desktop. Other settings include `binfmt`
emulation for `aarch64-linux`/`armv7l-linux`, `recursive-nix`, Wireshark and `rdma-core`/`qperf`;
a `drm-amd-display` flicker patch remains commented out.

### Visiting VMs

`castle` can take VMs that live on [`palace`](palace.md#vms) by
[live migration](../../deployment.md#vm-live-migration) while it's up; it never boots them itself.
Stopping one, including at shutdown and before suspend, migrates it back to `palace`; after
resuming, `castle` waits for it again. `slop-cannon` prefers `castle`, so it asks `palace` for it
as soon as it waits. The VMs are [`slop-cannon`](slop-cannon.md#migration) and
`migrate-test`.

- **Network:** `lan-untrusted` is a bridge on VLAN 120 of `et100g` (`lan-ut-phy`), with no address
  of `castle`'s own. dave's `castle` port carries VLAN 120 tagged for it.
- **Guard:** `castle` has no firewall, so `vm-guard.service` loads the `vm_guard` nftables table
  that pins each guest's MAC and drops VLAN tags.
- **Disk:** `slop-cannon-disk.service` connects the guest's disk from `cellar` over RDMA while the
  VM is waiting or running, and disconnects before suspend. LVM ignores it (`global_filter`), so
  `castle` never activates the guest's volume groups.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box: `castle`).

## Networking

- `et100g` (100G, MTU 9000) carries `lan-hi` (the `hi` assignment, also pinned by a kea
  reservation on its MAC) and `lan-lo`.
- `lan-lo` is a secondary network attachment: DHCPv4 with `UseGateway`/`UseDNS` off and RAs
  accepted with gateway/DNS use off — present for reaching `lo` devices, never a default route.
- `pub` is a `dummy` interface holding the box's
  [public IPv4 address](../../networking.md#public-addresses-on-boxes), routed to its `hi`
  address by the home routers. `castle.h.nul.ie` resolves to it (and the `hi` IPv6 address);
  `hi.castle.h.nul.ie` is the `hi` interface, for LAN traffic that should stay off the router.
  The box's own firewall is off, so the routers' filter is all that guards it from outside:
  they only let SSH in.
- `et2.5g` connects to `brian` port 2 for netboot and Wake-on-LAN; it carries no Linux network
  config and stays down while running. `et10g` is renamed and unused.

### Wake-on-LAN

The onboard Intel I225-V's NVM sets `DIS_1000_D3`, `DIS_100_D3` and `DIS_2500_D3` in
`IGC_I225_PHPM`, leaving only 10 Mbps available in D3. Because `brian` (`USW-Pro-XG-8-PoE`) does
not support 10 Mbps, the link drops on shutdown and suspend.

To avoid a full custom kernel build, `castle` overrides the in-tree `igc` driver with an
out-of-tree module (`igc-wol.nix`) built from the running kernel's source with
`igc-wol-allow-100mbps.patch` and enables `options igc wol_allow_100mbps=1`. When magic-packet WoL
is armed, the patched driver clears `IGC_PHPM_DIS_100_D3` on suspend/shutdown so the NIC holds a
100 Mbps link on `brian`, and restores the bit on resume.

## Notable config files

- [`nixos/boxes/home/castle/default.nix`](../../../nixos/boxes/home/castle/default.nix) — box
  config: netboot/NVMe-oF boot, 100G networking, GUI/audio, virtualisation.
- [`nixos/boxes/home/castle/vms.nix`](../../../nixos/boxes/home/castle/vms.nix) — `castle`'s side
  of the VMs it takes from `palace`: the `lan-untrusted` bridge. The VMs themselves, their disks
  and `castle`'s LVM filter are in
  [`migratable-vms.nix`](../../../nixos/boxes/home/migratable-vms.nix).
- [`nixos/boxes/home/castle/igc-wol.nix`](../../../nixos/boxes/home/castle/igc-wol.nix) —
  out-of-tree `igc` module override installed under `updates/`.
- [`nixos/boxes/home/castle/igc-wol-allow-100mbps.patch`](../../../nixos/boxes/home/castle/igc-wol-allow-100mbps.patch)
  — opt-in `wol_allow_100mbps` module parameter clearing `DIS_100_D3` in D3.
