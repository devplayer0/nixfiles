# object

Object storage and the Nix binary cache, plus HedgeDoc and wastebin.

- **Source:** [`shill/containers/object/`](../../../../../nixos/boxes/colony/vms/shill/containers/object)
  (`default.nix`, `garage-setup.py`, `ci-command.py`)
- **Host:** NixOS container on [`shill`](../README.md) (bind-mounts `/mnt/garage` and
  `/mnt/nix-cache` read-write)
- **nixpkgs:** `mine`

## Role

| Service | Port | Purpose |
| --- | --- | --- |
| Garage | `3900` (S3 API) / `3902` (S3 web) / `3903` (admin + web UI) | S3-compatible object storage (`garage_2`, single-node LMDB, `eu-central-1`, `.s3.nul.ie`) serving `s3.nul.ie` + `*.s3.nul.ie` and the built-in web admin UI at `garage.nul.ie`; data and metadata on `/mnt/garage` (`ext4`), provisioned by `garage-setup.service` with keys in `lib.my.c.colony.s3Keys` and shared age secrets |
| Harmonia | `5000` | Nix binary cache at `nix-cache.nul.ie` — `services.harmonia` serves a dedicated store rooted at `/var/lib/harmonia` (bind-mounted from `/mnt/nix-cache`), reading its files and database directly, signed with the `nix-cache.key` secret, with `auto-optimise-store` hard-linking identical files so CI's repeated whole-box closures don't exhaust the filesystem's inodes; a `harmonia` user with authorized keys exists for cache pushes: CI's is limited to the commands `ci/harmonia.py` runs (`ci-command.py`), and `slop-broker`'s on `palace` to the store protocol and GC roots (`services.slop-broker-cache`, see [`slop-broker.md`](../../../../slop-broker.md#binary-cache)) |
| HedgeDoc | `3000` | collaborative markdown notes at `md.nul.ie`; Postgres on [colony-psql](colony-psql.md); anonymous edits but no anonymous notes, email login, no open email registration |
| wastebin | `8088` | pastebin at `pb.nul.ie` |

Everything public is fronted by [middleman](middleman.md) (see its vhost table).

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this box: `object`).

## Backing services

- [colony-psql](colony-psql.md) — HedgeDoc's database.
- Garage buckets back other boxes' services: Gitea attachments and packages (with the `middleman` MIME hack
  for Docker manifests), Mastodon's `mastodon` bucket (public reads via `s3_web`) and the Bluesky PDS `pds` bucket on
  [toot](toot.md).

## Notable config files

- [`nixos/boxes/colony/vms/shill/containers/object/default.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/object/default.nix) — container definition and all services
- [`nixos/boxes/colony/vms/shill/containers/object/garage-setup.py`](../../../../../nixos/boxes/colony/vms/shill/containers/object/garage-setup.py) — idempotent Garage layout, bucket and key provisioning via the admin API
