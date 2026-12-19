# castle-ci

A Gitea Actions runner VM on [`castle`](castle.md). It runs CI jobs while `castle` is powered on,
off `colony` and isolated from the desktop. Its Nix store persists between jobs.

- **Source:** [`nixos/boxes/home/castle/ci-vm.nix`](../../../nixos/boxes/home/castle/ci-vm.nix)
  (both the guest and the VM)
- **Host:** VM on `castle`
- **nixpkgs:** `mine`

## VM resources

See [`castle`'s CI VM table](castle.md#ci-vm).

- **Memory:** a virtio balloon with free page reporting hands memory the guest frees back to
  `castle`. A timer drops the guest's clean page cache every few minutes so that it is freed too.
- **KVM:** `castle`'s `kvm_amd` allows nested virtualisation, so the guest has `/dev/kvm`.

## Role

The runner (`castle-ci`) takes up to four jobs at once, for these labels:

| Label | Runs in |
|---|---|
| `nix-kvm` | The VM itself, as the `gitea-runner` user, using the VM's Nix daemon and persistent store, with `/dev/kvm` |
| `ubuntu-26.04`, `debian-node-trixie` | Privileged Podman containers, as on [`git`](../colony/git.md#gitea-actions-runner) |

- **Only while `castle` is on:** Gitea hands a job to whichever matching runner polls for it.
  `nix-kvm` has no other runner yet, so its jobs wait while `castle` is off.
- **Store reuse:** `nix-kvm` jobs are untrusted Nix users, so they can't change store paths.
  Container jobs are root in the VM, so they could tamper with the store that later jobs use.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box:
`castle-ci`).

## Network

- The only interface, `lan-untrusted`, is a TAP device on `castle`'s `lan-untrusted` bridge (VLAN
  120 on `et100g`). The routers limit `untrusted` to the Internet.
- A static `untrusted` address with Cloudflare DNS, as on [`nix-meister`](nix-meister.md#network).
- dave's `castle` port must carry VLAN 120 tagged; see
  [switch configuration](switches.md#switch-configuration).

## Boot and storage

The VM boots the guest's kernel and initrd directly from `castle`'s store, with no bootloader.

- **Disk:** `/nix` is the `nvmeof/castle-ci` thin LV, formatted on first boot. `/persist` is a
  directory on it. The root is a tmpfs.
- **Seeding:** `castle` builds a squashfs image of the guest's system closure and attaches it
  read-only. An initrd service copies the paths missing from the guest's store, then the guest
  registers them on boot.
  - The first boot copies the whole closure, which takes about a minute.
  - Later boots copy only what changed.
- **Runner token:** QEMU passes `castle`'s copy of the registration token through firmware config
  (`opt/castle-ci/runner-token`). The guest holds no secrets of its own.
- **No deploy node:** `my.deploy.enable` is off. Deploy `castle`, then restart `vm@castle-ci` on
  it. Root accepts the usual SSH key.

## Notable config files

- [`nixos/boxes/home/castle/ci-vm.nix`](../../../nixos/boxes/home/castle/ci-vm.nix) — the guest,
  the store image and seeding, and `castle`'s VM and bridge.
