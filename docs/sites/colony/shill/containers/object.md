# object

Object storage and the Nix binary cache, plus HedgeDoc and wastebin.

- **Source:** [`shill/containers/object/`](../../../../../nixos/boxes/colony/vms/shill/containers/object)
  (`default.nix`, `garage-setup.py`)
- **Host:** NixOS container on [`shill`](../README.md) (bind-mounts `/mnt/minio`, `/mnt/garage`
  and `/mnt/nix-cache` read-write)
- **nixpkgs:** `mine`. The MinIO server, CLI, and service module come from the temporary `nixpkgs-26-05` pin until object storage is migrated.

## Role

| Service | Port | Purpose |
| --- | --- | --- |
| MinIO | `9000` (S3) / `9001` (console) | S3-compatible object storage, `s3.nul.ie` + `*.s3.nul.ie` (virtual-host style via `MINIO_DOMAIN`), console at `minio.nul.ie`; region `eu-central-1`; data on the `/mnt/minio` XFS volume |
| Garage | `3900` (S3 API) / `3902` (S3 web) / `3903` (admin + web UI) | S3-compatible object storage (`garage_2`, single-node LMDB, `eu-central-1`, `.s3.nul.ie`) staged alongside MinIO ahead of cutover; built-in web admin UI at `garage.nul.ie`; data and metadata on `/mnt/garage` (`ext4`), provisioned by `garage-setup.service` with keys in `lib.my.c.colony.s3Keys` and shared age secrets |
| Harmonia | `5000` | Nix binary cache at `nix-cache.nul.ie` — `harmonia-dev` cache serves `shill`'s `/nix/store` out of a dedicated store view rooted at `/var/lib/harmonia` (bind-mounted from `/mnt/nix-cache`), signed with the `nix-cache.key` secret; a `harmonia` user with authorized keys exists for cache pushes, including `slop-broker`'s on `palace`, which is restricted to the store protocol and GC roots (`services.slop-broker-cache`, see [`slop-broker.md`](../../../../slop-broker.md#binary-cache)) |
| HedgeDoc | `3000` | collaborative markdown notes at `md.nul.ie`; Postgres on [colony-psql](colony-psql.md); anonymous edits but no anonymous notes, email login, no open email registration |
| wastebin | `8088` | pastebin at `pb.nul.ie` |

Everything public is fronted by [middleman](middleman.md) (see its vhost table). The
`minio-client` is installed and the user's `~/.mc/config.json` points at an age-secret config.
`minio-2025-10-15T17-29-55Z` is allowlisted via `permittedInsecurePackages` (flagged as a TODO).

## Network assignments

See the consolidated [network assignments](../../../../networking.md#box-assignments) table (this box: `object`).

## Backing services

- [colony-psql](colony-psql.md) — HedgeDoc's database.
- MinIO buckets back other boxes' services: Gitea attachments and packages (with the `middleman` MIME hack
  for Docker manifests), Mastodon's `mastodon` bucket and the Bluesky PDS `pds` bucket on
  [toot](toot.md).

## Notable config files

- [`nixos/boxes/colony/vms/shill/containers/object/default.nix`](../../../../../nixos/boxes/colony/vms/shill/containers/object/default.nix) — container definition and all services
- [`nixos/boxes/colony/vms/shill/containers/object/garage-setup.py`](../../../../../nixos/boxes/colony/vms/shill/containers/object/garage-setup.py) — idempotent Garage layout, bucket and key provisioning via the admin API
