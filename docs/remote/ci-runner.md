# ci-runner

The image for ephemeral Gitea Actions runners started on demand on an OpenStack provider
(OVHcloud Public Cloud). Each instance takes one job and powers off; nothing about it persists.
This is a prototype for [moving CI off colony](https://git.nul.ie/dev/nixfiles/issues/69).

- **Source:** [`nixos/boxes/ci-runner/default.nix`](../../nixos/boxes/ci-runner/default.nix)
  (bootstrap in [`bootstrap.py`](../../nixos/boxes/ci-runner/bootstrap.py))
- **Host:** OpenStack instance, created from an uploaded image
- **nixpkgs:** `mine`

## Role

- Registers an ephemeral runner (`act_runner register --ephemeral`), runs one job directly on the
  instance (`:host` labels) and powers off when the job ends or anything fails. The scaler
  deletes powered-off instances.
- Not a deploy target (`my.deploy.enable = false`): instances only ever run the image they were
  created from.

## Network assignments

None. The instance takes IPv4 from DHCP and IPv6 from router advertisements or, where the
provider only publishes it in metadata, from `network_data.json` (see below).

## Image

- `nix build .#nixosConfigurations.ci-runner.config.my.buildAs.openstack` builds a compressed
  qcow2 with a hybrid GPT layout and GRUB for both BIOS and UEFI, so it boots whichever firmware
  the image properties select. Building it needs KVM.
- The closure is kept small for fast instance creation: no primary user or home-manager
  environment, no GUI defaults, no `pkgs` registry entry and no `nixfiles-mutable` service, which
  would put the whole flake source in the image and change it on every commit.
- The root filesystem grows to the instance's disk at boot.

## Bootstrap

`ci-runner-bootstrap.service` runs as root once the network is online:

1. Reads `user_data` and `network_data.json` from a config drive (label `config-2`), or from the
   metadata service at `169.254.169.254` when there is none.
2. Adds any static IPv6 addresses and routes from `network_data.json` as a drop-in for the
   `80-ether` network.
3. Registers the runner with the URL, registration token, name and labels from user-data, a JSON
   object:

   ```json
   {"url": "https://git.nul.ie", "token": "…", "name": "ci-…", "labels": ["nixos:host"]}
   ```

The bootstrap and runner log to the console as well as the journal, so the provider's console log
shows how an instance came up.

## Isolation

- Jobs run as the untrusted `gitea-runner` user. A trusted Nix user is root-equivalent, so the
  settings jobs need (`sandbox-fallback = false`, binary caches) are in the image's `nix.conf`.
- The registration token never reaches `gitea-runner`: the bootstrap registers as root, and an
  nftables output rule rejects non-root connections to the metadata service. The config drive is
  only readable by root.
- The instance itself is the boundary between jobs: it serves one job and is deleted.

## Notable config files

- [`nixos/boxes/ci-runner/default.nix`](../../nixos/boxes/ci-runner/default.nix) — image layout,
  runner and bootstrap units, Nix settings, metadata firewall rule.
- [`nixos/boxes/ci-runner/bootstrap.py`](../../nixos/boxes/ci-runner/bootstrap.py) — metadata,
  IPv6 and runner registration.
