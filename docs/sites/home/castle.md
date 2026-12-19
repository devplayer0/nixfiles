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

### CI VM

`castle` runs [`castle-ci`](castle-ci.md), a Gitea Actions runner VM, while it is powered on. The
guest is built with `castle`'s config, so deploying `castle` updates it.

| VM | vCPUs | RAM | Disk | Network |
|---|---|---|---|---|
| [`castle-ci`](castle-ci.md) | 16c × 2t (overcommitted) | 32 GiB, ballooned | `nvmeof/castle-ci` LV, plus a read-only image of the guest's system | `lan-untrusted` bridge |

- `vm@castle-ci` has a low CPU and IO weight, so the desktop wins under contention.
- The VM doesn't restart when `castle` switches; restart `vm@castle-ci` to boot a new guest
  system.
- The `lan-untrusted` bridge holds `lan-ut-phy` (VLAN 120 on `et100g`) and the VM's TAP device.
  `castle` itself has no address on it.

### Other configuration

Both firewalls are disabled on this trusted `hi` desktop. Other settings include `binfmt`
emulation for `aarch64-linux`/`armv7l-linux`, `recursive-nix`, Wireshark and `rdma-core`/`qperf`;
a `drm-amd-display` flicker patch remains commented out.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box: `castle`).

## Networking

- `et100g` (100G, MTU 9000) carries `lan-hi` (the `hi` assignment, also pinned by a kea
  reservation on its MAC) and `lan-lo`.
- `lan-ut-phy` (VLAN 120) is bridged to the [`castle-ci`](castle-ci.md) VM only, with no
  address on `castle`.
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
- [`nixos/boxes/home/castle/ci-vm.nix`](../../../nixos/boxes/home/castle/ci-vm.nix) — the
  `castle-ci` guest and the VM that runs it.
- [`nixos/boxes/home/castle/igc-wol.nix`](../../../nixos/boxes/home/castle/igc-wol.nix) —
  out-of-tree `igc` module override installed under `updates/`.
- [`nixos/boxes/home/castle/igc-wol-allow-100mbps.patch`](../../../nixos/boxes/home/castle/igc-wol-allow-100mbps.patch)
  — opt-in `wol_allow_100mbps` module parameter clearing `DIS_100_D3` in D3.
