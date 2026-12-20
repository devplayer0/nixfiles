# palace

The physical VM host for the home site. Runs the `river`, `cellar`, `sfh`, `slop-cannon` and
`nix-meister` VMs and feeds them SR-IOV VFs, PCI NVMe drives, LVM disks and NVMe-oF disks.

- **Source:** [`nixos/boxes/home/palace/default.nix`](../../../nixos/boxes/home/palace/default.nix)
  (VM definitions in [`palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix))
- **Host:** physical
- **nixpkgs:** `mine-stable`

## Hardware

| Component | Inventory |
|---|---|
| Platform | Gigabyte X399 DESIGNARE EX |
| CPU | AMD Ryzen Threadripper 1950X (16 cores / 32 threads) |
| Memory | 128 GiB |
| Host storage | 500 GB Samsung SSD 860 EVO containing the EFI partition and the `main` LVM thin pool |
| Bulk storage | Three 8 TB Seagate IronWolf disks in the `hdds` VG, providing the RAID-backed `hdd-storage` and `frigate` LVs |
| NVMe storage | Three 2 TB Samsung NVMe devices passed through to `cellar`; SPDK combines them as the `NVMeRaid` RAID 0 device |
| Network / graphics | Mellanox ConnectX-4 100G adapter using SR-IOV, two Intel I211 Gigabit Ethernet controllers (the only BASE-T NICs), and an AMD Radeon RX 550/560-family GPU |

## Role

- Home hypervisor: VMs are declared in `my.vms.instances`
  ([`palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix)); disks are LVs in
  the `main` thin pool (`services.lvm.boot.thin.enable`).
- AMD box (`kvm-amd`, `amd_iommu=on`, microcode updates); the kernel is built with
  `ACPI_APEI_PCIEAER`/`PCIEAER` for the PCIe passthrough work below.
- Runs [`slop-broker`](../../slop-broker.md) for `slop-cannon`'s agents (see
  [below](#slop-broker)).

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box: `palace`).

## Networking

100G `uplink-dave` (mlx5, MTU 9000) connects to the `dave` switch and carries `lan-hi` (VLAN 100,
the `hi` assignment). A udev rule creates seven SR-IOV VFs on the PF. Two physically separate Intel
connections lead to `jim`: `host-jim` serves `palace` and `sfh`, while `river-jim-phy` is exported
exclusively to `river`.

- `lan-core` is a bridge with the `core` assignment (no gateway); the 1G `host-jim` connection and
  the `lan-lo-phy` VLAN ride on it. `lan-lo` is a second, L3-less bridge used for VM netboot and
  `lo` clients.
- The separate 1G `river-jim-phy` connection is exported exclusively to `river` as the
  passthru-mode macvtap `river-jim-tap`; the guest names it `lan-jim`. Direct PCI passthrough is
  blocked by its shared X399 IOMMU group; see [PCI isolation](#pci-isolation).

### PCI isolation

The Intel I211 controllers at `04:00.0` (`river-jim-phy`) and `06:00.0` (`host-jim`) share IOMMU
group 13 with chipset USB/SATA controllers, PCIe bridges and the wireless controller. Passing
only the router NIC through VFIO would leave the group nonviable; detaching the whole group
would remove essential host devices. The dedicated passthru-mode macvtap keeps the NIC host-owned.
Direct passthrough would need a NIC or firmware layout that isolates the controller.

Keep both Intel connections: `host-jim` provides independent host management and VM netboot,
while `river-jim-phy` carries the router's redundant trunk. The host physical router interface and
its macvtap both use `hiMTU`; the macvtap enables all-multicast reception so guest RSTP can receive
BPDUs without a guest-to-host receive-filter synchronization service.

### End-to-end interface topology

```text
dave
└─ palace uplink-dave (ConnectX-4 PF)
   ├─ VLAN 100 ───────────────────────────────> palace lan-hi ───> cellar NVMe/RDMA (guest disks)
   ├─ VLAN 120 lan-ut-phy ─────> palace lan-untrusted
   │  └─ vm-slop-cannon ──────────> slop-cannon lan-untrusted
   ├─ VF 0  cellar-hi ────────────────────────> cellar lan-hi
   ├─ VF 1  river-rdma ───────────────────────> river rdma-hi ──> cellar NVMe/RDMA
   ├─ VF 2  sfh-hi ───────────────────────────> sfh lan-hi ─────> cellar NVMe/RDMA
   ├─ VF 3  sfh-ctrs ─────────────────────────> sfh ctrs-hi
   │                                             ├─> hass host0
   │                                             └─> unifi host0
   ├─ VF 4  river-dave ───────────────────────> river lan-dave ──┐
   └─ VF 6  nix-meister-ut ───> nix-meister lan-untrusted        │
                                                                 ├─> river lan (RSTP)
jim                                                              │
├─ palace river-jim-phy ── river-jim-tap ─────> river lan-jim ───┘
└─ palace host-jim ──> palace lan-core
   ├─ sfh-core-tap ───────────────────────────> sfh ctrs-core ──> unifi lan-core
   └─ VLAN 110 lan-lo-phy ──> palace lan-lo
      └─ sfh-lo-tap ──────────────────────────> sfh ctrs-lo
                                                  ├─> sfh PXE
                                                  └─> hass lan-lo
```

Inside `river`, `lan-dave` and `lan-jim` terminate on the shared `lan` RSTP bridge. `lan-core` is a
MACVLAN above it; `lan-hi`, `lan-lo` and `lan-untrusted` are VLAN uppers. `river` also adds its
Digiweb VLANs 10 and 140 to this bridge. `rdma-hi` is deliberately outside it.

VF 4 explicitly enables trust and disables MAC spoof checking for bridge traffic, which can use
MACs other than the VF's assigned address. Its automatic link state follows the physical port;
the storage VFs retain forced link state so local VF-to-VF storage can continue without carrier.
The firmware must expose enough VFs before the udev allocation can succeed.

### Interface map

The physical connections terminate on `palace`; PCI VFs and virtual interfaces hand traffic
from the host to its guests. Interface names in the destination columns belong to that box.

#### Physical connections

| Switch port | Host interface | Host networks | Guest handoff |
|---|---|---|---|
| `dave` `palace` | `uplink-dave` | VLAN 100 → `lan-hi`; VLAN 120 → `lan-ut-phy` (in the `lan-untrusted` bridge) | Seven PCI VFs, listed below; `vm-slop-cannon` on `lan-untrusted` |
| `jim` `palace` | `host-jim` | Native `core` → `lan-core`; VLAN 110 → `lan-lo-phy` → `lan-lo` | `sfh-core-tap` and `sfh-lo-tap` |
| `jim` `river` | `river-jim-phy` | No host L3 configuration | `river-jim-tap` macvtap → `river` `lan-jim` |

#### ConnectX-4 VFs

All seven VFs belong to `uplink-dave`. VLAN filtering and carrier policy are applied on the PF.

| VF / PCI BDF | QEMU device | Guest | Guest interface | VLAN / carrier | Role |
|---|---|---|---|---|---|
| 0 / `44:00.1` | `cellar-hi` | [cellar](cellar.md) | `lan-hi` | 100 / forced up | Storage target and management |
| 1 / `44:00.2` | `river-rdma` | [river](river.md#storage) | `rdma-hi` | 100 / forced up | Dedicated NVMe/RDMA root path |
| 2 / `44:00.3` | `sfh-hi` | [sfh](sfh/README.md) | `lan-hi` | 100 / forced up | NVMe/RDMA root and management |
| 3 / `44:00.4` | `sfh-ctrs` | [sfh](sfh/README.md#networking) | `ctrs-hi` | 100 / forced up | Container `hi` network |
| 4 / `44:00.5` | `river-dave` | [river](river.md#virtual-machine-and-network-attachment) | `lan-dave` | Unfiltered trunk / automatic | Preferred RSTP attachment |
| 5 / `44:00.6` | — | — | — | — | Spare (was `slop-cannon`'s, which moved to a bridge so it can migrate) |
| 6 / `44:00.7` | `nix-meister-ut` | [nix-meister](nix-meister.md#network) | `lan-untrusted` | 120 / automatic | Builder's only network. MAC spoof checking is on. |

#### Virtual Ethernet handoffs

| Host interface | Kind / parent | Guest interface | Downstream use |
|---|---|---|---|
| `river-jim-tap` | Passthru macvtap on `river-jim-phy` | `river` `lan-jim` | Backup RSTP attachment |
| `sfh-core-tap` | TAP on `lan-core` | `sfh` `ctrs-core` | `unifi` `lan-core` |
| `sfh-lo-tap` | TAP on `lan-lo` | `sfh` `ctrs-lo` | PXE boot; `hass` `lan-lo` |
| `vm-slop-cannon` | TAP on `lan-untrusted` | `slop-cannon` `lan-untrusted` | Agents' only network; `vm_guard` pins its MAC and drops VLAN tags |

`sfh` keeps no L3 configuration on the three `ctrs-*` parents. Its nspawn configuration creates the
container-side names shown above; `host0` remains the default `hi` interface in both containers.
See [the `sfh` page](sfh/README.md#networking) for its container-oriented view and
[failover validation](router-failover.md) for tested failure scenarios and maintenance checks.

## VMs

The RAID-backed `hdds` LVs need `dm-raid` loaded in the initrd: LVM's initial autoactivation can
run before stage-two module loading. `sfh` requires the `frigate` LV before QEMU can start.

| VM | vCPUs | RAM | Passthrough | Notes |
|---|---|---|---|---|
| `cellar` | 8c × 2t | 16 GiB | `cellar-hi` VF 0 (`44:00.1`); NVMe `41:00.0`–`43:00.0` | pinned to NUMA node 1; split IRQ chip + vIOMMU |
| `river` | 3c × 2t | 4 GiB | `river-rdma` VF 1 (`44:00.2`), `river-dave` VF 4 (`44:00.5`), `river-jim-tap` | only an ESP local disk (plus an installer ISO) — root is NVMe-oF from `cellar` |
| `sfh` | 8c × 2t | 16 GiB | `sfh-hi` VF 2 (`44:00.3`), `sfh-ctrs` VF 3 (`44:00.4`); two USB host ports | no boot disk — netboots; gets the `hdds/frigate` LV |
| `slop-cannon` | 16c × 2t | 24 GiB | none (virtio-net on `lan-untrusted`) | disk is NVMe-oF from `cellar`, connected by `palace` (plus an installer ISO); fixed CPU and machine models for migration |
| `nix-meister` | 16c × 2t | 32 GiB | `nix-meister-ut` VF 6 (`44:00.7`) | disk is NVMe-oF from `cellar`, connected by `palace` (plus an installer ISO) |
| `migrate-test` | 2c × 1t | 4 GiB | none | not started at boot; a disposable guest for exercising [live migration](../../deployment.md#vm-live-migration) to `castle`, with no disk or network |

`slop-cannon`'s and `nix-meister`'s vCPUs are overcommitted (the VMs total more vCPUs than the
host's 32 threads) so agents and builds can burst; both units have a low `CPUWeight`, so `cellar`,
`river` and `sfh` win under contention.

Boot ordering is enforced with systemd dependencies: `vm@river` waits for `cellar`'s SSH port (and
for the `river-jim-tap` device), and `vm@sfh` waits for `river` — storage first, then the router,
then everything that boots off both. `vm@slop-cannon` and `vm@nix-meister` wait only for their
disks (below); nothing waits for them.

`vm@` units don't restart on deploy (`restartIfChanged = false`); a changed VM config applies the
next time the VM starts.

### Guest disks on `cellar`

`palace` is an NVMe-oF initiator for its untrusted guests: `slop-cannon`'s disk
(`nqn.2016-06.io.spdk:slop-cannon`) and `nix-meister`'s disk (`nqn.2016-06.io.spdk:nix-meister`)
on [`cellar`](cellar.md) are connected by `palace` (`my.nvme.uuid` is its host NQN) and passed to
QEMU as virtio disks. Neither guest speaks NVMe-oF itself: SPDK only checks the host NQN, which
root in a guest could forge.

`palace` hosts `cellar`, so both connections are kept out of `palace`'s own boot and shutdown:

- `slop-cannon-disk.service` and `nix-meister-disk.service` wait for `cellar`'s SSH port, run
  `nvme connect -t rdma` over `lan-hi` and disconnect on stop. Each is `BindsTo` / `After`
  `vm@cellar`, and only its own `vm@` unit requires it. Nothing in the initrd, `fileSystems` or
  `multi-user.target` uses these disks.
- Shutdown runs in reverse: the guest VM, then its disk disconnect, then `cellar`.
- `--ctrl-loss-tmo 60`: if `cellar` dies, the controller is removed after a minute and QEMU sees
  I/O errors, instead of the kernel retrying forever.
- `devices/global_filter` rejects `/dev/nvme*` in `lvm.conf`, so `palace` never activates a
  guest's volume group (also called `main`). `palace` has no NVMe of its own.
  - The filter has no accept pattern: LVM accepts a device if any of its names matches one, and
    the disks' `/dev/disk/by-*` links would.
  - Without it, `palace` sees multiple VGs called `main`, and LVM commands naming `main` refuse to
    run.

## `slop-broker`

`palace` runs [`slop-broker`](../../slop-broker.md), which carries out privileged operations for
the agents on `slop-cannon` after policy and, usually, a human approve them.

- `slop-cannon` reaches it over SSH, with a requester key held on the VM, as `castle` and `tower`
  do. The routers let only `slop-cannon` reach `palace`'s SSH from `untrusted`. Policy is set per
  operation in [`palace/slop-broker.nix`](../../../nixos/boxes/home/palace/slop-broker.nix).
  - The VM also still has a `vhost-vsock-pci` device, which the broker accepts by its CID. It stays
    until SSH has proven itself; it can't follow the VM to another host.
- The broker holds the deploy key (age secret `palace/slop-broker-deploy.key`). That key is root on
  every box, so `palace` must be treated as being as sensitive as a workstation with `.keys/`.
- Deploys and cache builds run on [`nix-meister`](nix-meister.md) (`services.slop-broker-builder`),
  which the broker reaches over SSH (`services.slop-broker.deploy.builder`). Built store paths are
  copied directly from `nix-meister`'s store to deployment targets or to `object` without landing
  in `palace`'s store.
- `slop ssh` and `slop cp` ask, with five-minute and one-hour leases on offer.
- Agents can publish dev servers with `slop preview` (see
  [Previews](../../slop-broker.md#previews)). Each one asks, with a one-hour lease on offer except
  for public names. The preview listener (port 8096) is open only to `doorman`.
- Agents can tunnel into `lo` (bridge `lan-lo`) and `core` (`lan-core`) with `slop net`, over their
  requests' own connections. Joining asks, with a one-hour lease on offer, and each timed firewall
  grant asks again.
  - Tunnels get addresses from small static pools (`.64` to `.79` of each, and `::a:0/124` on
    `lo`), clear of the routers' DHCP pools.
  - `lan-core` forwards LLDP to `01:80:c2:00:00:0e` (`GroupForwardMask`), which Linux bridges
    otherwise keep, so a tunnel on `core` hears `jim`. `huginn` and `unifi` see `jim` as a
    neighbour through it too.
  - The firewall deletes only its own tables when it reloads (`flushRuleset = false`), because
    flushing everything would remove the broker's `table bridge slop_broker` and leave tunnels
    unfiltered.
- Agents' use of the builder (the `builder` step of `slop deploy` and `slop build`) asks, showing
  the commits and their diff, with a one-hour lease on offer; commits already on `master` don't
  ask. `slop build` then pushes without asking again, while deploys still ask once built.
- `slop build` outputs are pushed to the binary cache on [`object`](../colony/shill/containers/object.md)
  as `harmonia`, with a key of the broker's own (age secret `palace/slop-broker-cache.key`) whose
  forced command allows only the store protocol and adding GC roots (see
  [Binary cache](../../slop-broker.md#binary-cache)).
- The broker's age identity (age secret `palace/slop-broker-age.key`, public key
  `.keys/slop-broker.pub`) is a recipient of every secret, so it can carry out `slop secret`. Its
  builder looks each request's file up on `master` and evaluates `master`'s `secrets.nix` for the
  approval (see [Secrets](../../slop-broker.md#secrets)). Listing a secret's keys doesn't ask;
  everything else does, and reading one never offers a lease.
- Answer requests on `palace` as `dev` with `slop-approve`. In a terminal it shows each request
  in full, asks for an answer and waits for new ones.
  - From scripts: `slop-approve list` (pending requests and what's in force),
    `slop-approve <id> <decision>` and `slop-approve end <id>` (any unique ID prefix).
  - `slop-approve log` shows recent requests, answers and results from the audit log
    (`/var/lib/slop-broker/audit.sqlite`, also in the journal).
- The [approvals web app](../../slop-broker.md#approvals-web-app) listens on TCP port 8095,
  which the firewall opens only to `doorman`, the reverse proxy for `approve.slop.nul.ie`.
  Approvers sign in through Pocket ID (client secret in age secret
  `palace/slop-broker-oidc-secret`); its sessions, push subscriptions and push signing key are in
  `/var/lib/slop-broker/web`.
- Requesters and approvers on other boxes log in over SSH as `slop`, whose keys can only run the
  broker's forced command (see
  [Other requesters and approvers](../../slop-broker.md#other-requesters-and-approvers)). The
  requesters `castle` and `tower` share the `agent` policy with `slop-cannon`. `castle` also has
  an approver key (`sshApprovers.castle`).

## Notable config files

- [`nixos/boxes/home/palace/default.nix`](../../../nixos/boxes/home/palace/default.nix) — host
  hardware, networkd (links/bridges/SR-IOV), LVM.
- [`nixos/boxes/home/palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix) —
  VM instances, boot ordering and guest disk connections.
- [`nixos/boxes/home/migratable-vms.nix`](../../../nixos/boxes/home/migratable-vms.nix) — VMs
  shared with `castle` for live migration.
- [`nixos/boxes/home/palace/slop-broker.nix`](../../../nixos/boxes/home/palace/slop-broker.nix) —
  the broker's policy for `slop-cannon`, its deploy key and the VM's vsock device.
