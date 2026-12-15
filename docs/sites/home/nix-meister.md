# nix-meister

The builder VM for [`slop-broker`](../../slop-broker.md). Evaluates and builds commits for
`slop deploy` and `slop build` on its own store on [`cellar`](cellar.md)'s NVMe, keeping
agent-written Nix off [`palace`](palace.md).

- **Source:** [`nixos/boxes/home/palace/vms/nix-meister.nix`](../../../nixos/boxes/home/palace/vms/nix-meister.nix)
  (the VM itself in [`palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix))
- **Host:** VM on `palace`
- **nixpkgs:** `mine-stable`

## VM resources

| vCPUs | RAM | Disk | Network | Other |
|---|---|---|---|---|
| 16c × 2t (overcommitted) | 32 GiB | 384 GiB virtio, NVMe-oF from `cellar` via `palace` | SR-IOV VF 6 (`44:00.7`) on VLAN 120 | installer ISO |

`vm@nix-meister` has a low `CPUWeight` on `palace`, so `cellar`, `river` and `sfh` win under
contention. `palace` has `kvm_amd` `nested=1`, so the guest has `/dev/kvm`.

## Role

- Runs `services.slop-broker-builder` and its own `nix-daemon`; nothing else.
- Reached over SSH by `slop-broker` on `palace`, which streams built store paths from `nix-meister`
  directly to deployment targets or to the Harmonia cache on `object` without storing them on
  `palace`.
- A normal deploy node (`deploy .#nix-meister`, `ssh-machine nix-meister`).

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box:
`nix-meister`).

## Network

- The only interface, `lan-untrusted`, is SR-IOV VF 6 on `palace`. The NIC tags and filters VLAN
  120 and enforces MAC spoof checking on the host side. The guest loads `mlx5_core` at boot.
  See the [VF attachment table](palace.md#connectx-4-vfs).
- A static `untrusted` address (outside both routers' DHCP pools), MTU 1500. DNS is Cloudflare,
  as `untrusted`'s DHCP and RAs hand out; the routers' resolvers aren't reachable from
  `untrusted`.
- The routers keep `untrusted` to the Internet (see
  [Untrusted clients](../../networking.md#untrusted-clients)). `git.nul.ie` resolves to a colony
  IPv6 address, which is rejected, so Git falls back to IPv4 immediately.
- SSH:
  - From `hi` and `lo` through the routers.
  - From the Internet to the VM's public address (a routed /32 on a `pub` dummy interface,
    see [Public addresses on boxes](../../networking.md#public-addresses-on-boxes)) and to
    its IPv6 address.
  - `nix-meister.h.nul.ie` resolves to the public address, and
    `untrusted.nix-meister.h.nul.ie` to the `untrusted` one.
- The VM shares layer 2 with `slop-cannon` and other clients on the `untrusted` VLAN;
  `slop-broker` pins host keys in its `known_hosts` file (`StrictHostKeyChecking=accept-new`).

## Storage

- One 384 GiB virtio disk: GPT with a 2 GiB ESP (partition label `esp`) and an LVM PV in VG `main`.
- `nix-meister-persist` (16 GiB ext4) holds `/persist` (including the bare Git mirror in
  `/var/lib/slop-broker-build`, logs and SSH host keys); `nix-meister-nix` (the remaining ~366 GiB
  ext4) holds `/nix` and `/nix/tmp` (`nix-daemon`'s `TMPDIR`).
- The root is `tmproot`; `services.fstrim` trims freed blocks back to `cellar`.
- `nix.settings.min-free` and `max-free` collect garbage automatically when free space in `/nix`
  gets low; GC roots for in-flight deploys are managed by `slop-broker-builder`.
- The disk is `nqn.2016-06.io.spdk:nix-meister` on [`cellar`](cellar.md), connected by `palace`
  (see [`palace`'s guest disk notes](palace.md#guest-disks-on-cellar)). The guest never speaks
  NVMe-oF.

## Users and secrets

- No `user-passwd.txt` (`my.user.passwordSecret = null`): the box runs agent-written Nix on
  `untrusted`, so it gets no shared secrets. `dev` and `deploy` authenticate with SSH keys only.
- `slop-broker-build` (created by `services.slop-broker-builder`) owns the read-only Gitea deploy
  key for `dev/nixfiles` (age secret `nix-meister/slop-broker-git.key`, encrypted to the VM's SSH
  host key) and accepts only the broker's forced-command SSH key.

## Notable config files

- [`nixos/boxes/home/palace/vms/nix-meister.nix`](../../../nixos/boxes/home/palace/vms/nix-meister.nix) —
  the box: builder service, Nix GC thresholds, disk layout, network.
- [`nixos/boxes/home/palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix) —
  the VM on `palace` and `nix-meister-disk.service`.
- [`nixos/boxes/home/palace/default.nix`](../../../nixos/boxes/home/palace/default.nix) — VF 6 on
  `uplink-dave`, the NVMe host ID and the LVM filter.
- [`nixos/boxes/home/palace/slop-broker.nix`](../../../nixos/boxes/home/palace/slop-broker.nix) —
  `services.slop-broker.deploy.builder` pointing at `nix-meister`.
