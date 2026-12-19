# git

The Gitea VM — source hosting and CI for the boxes (`git.nul.ie`).

- **Source:** [`nixos/boxes/colony/vms/git/`](../../../nixos/boxes/colony/vms/git)
  (`default.nix`, `gitea.nix`, `gitea-actions.nix`)
- **Host:** VM on `colony`
- **nixpkgs:** `mine`

## Role

### Gitea

The Git forge at `git.nul.ie` (self-registration disabled), configured in
[`gitea.nix`](../../../nixos/boxes/colony/vms/git/gitea.nix).

- Backed by PostgreSQL on [`colony-psql`](shill/containers/colony-psql.md) (waited on via
  `lib.my.systemdAwaitPostgres`), with `database.MAX_OPEN_CONNS` capped so web spikes on Gitea
  cannot exhaust PostgreSQL connections for other services.
- LFS enabled; all object storage (incl. LFS and packages) is on Garage at `s3.nul.ie` (bucket
  `gitea`, on [`object`](shill/containers/object.md)) — the secret (`gitea/s3.txt`, shared with
  `object`) is spliced into `app.ini` at startup.
- Mail goes out via `mail.nul.ie`, including the issue-reply incoming-mail poller.
- **Sign-in with Pocket ID:** `preStart` adds or updates the `id.nul.ie` OpenID Connect login
  source. The client `gitea` and its secret `gitea/oidc-secret.txt` are declared on
  [`middleman`](shill/containers/middleman.md#pocket-id).
  - Registration stays disabled, so a Pocket ID sign-in can't create an account. The first one
    links to an existing account after signing in with its password.
  - It runs before the server, which only reads login sources at startup. If it fails, Gitea
    starts without the source and logs a warning.
  - The CLI only takes the secret as an argument, so it is briefly visible in the process list
    while `preStart` runs.

### Gitea Actions runner

One Docker-mode instance (`main-docker`) on podman (privileged, `podman` network), configured in
[`gitea-actions.nix`](../../../nixos/boxes/colony/vms/git/gitea-actions.nix).

- Labels for `node:24-trixie` and the self-built `git.nul.ie/dev/actions-ubuntu:26.04` images.
- Runs as a fixed `gitea-runner` user (not `DynamicUser`) so it can read its token; jobs have a
  configured timeout.
- Gitea's `actions.ENDLESS_TASK_TIMEOUT` matches the runner's job timeout. Otherwise the server's
  shorter default marks long builds as failed while the runner keeps working on them.
- The action cache lives on a dedicated disk (`/var/cache/gitea-runner`).
- Executes the repo's own `.gitea/workflows/ci.yaml`.
- [`castle-ci`](../home/castle-ci.md) registers a runner with the same labels (and a host-mode
  `nix-kvm` label) while `castle` is powered on.

### nginx and Anubis

Terminates TLS for `git.nul.ie` (and a default vhost), gates browser traffic with the shared
`my.anubis` module (`anubis-gitea` via nginx `auth_request` over its Unix socket), and proxies
verified requests directly to Gitea on `:3000`. ACME (Let's Encrypt, production) issues `nul.ie` +
`*.nul.ie` via the Cloudflare DNS-01 challenge.

- **Bot mitigation:** Anubis denies known AI and pathological scrapers first, then weighs browser
  User-Agents, source archive downloads (`/archive/`, including the API archive endpoint) and
  expensive repository web routes (`blame`, `commits`, `commit`, `src/commit`, `actions`, `search`,
  `graph`, `compare`) into a single proof-of-work challenge threshold so one browser cookie covers
  every route without invalidating open tabs. `nginx` also applies global and per-IP `limit_conn`
  caps on those heavy routes.
- **Direct programmatic routes:** `/api/` (other than archive downloads), `/v2/` (OCI registry),
  `/attachments/`, `/user/oauth2/` (Pocket ID callback), Git smart HTTP / LFS, and
  `/releases/download/` set `anubis.bypass = true` so `git`, `tea`, `gitea-runner`, `netboot` and
  OCI pulls never hit Anubis.

### podman

Local container backend for the runner; `/var/lib/containers` is an XFS data disk, and the default
`10.88.0.0/16` podman subnet is allowed to forward.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box: `git`).

## Storage

- `/var/lib/gitea` — the `git` LV (repositories, config).
- `/var/cache/gitea-runner` — the `gitea-actions-cache` LV.
- `/var/lib/containers` — the `oci` LV (XFS with project quotas). Despite the
  name this is local to the `git` VM and unrelated to `whale2`'s `oci`
  network.

## Notable config files

- [`nixos/boxes/colony/vms/git/default.nix`](../../../nixos/boxes/colony/vms/git/default.nix) — VM config, nginx + ACME, podman, firewall.
- [`nixos/boxes/colony/vms/git/gitea.nix`](../../../nixos/boxes/colony/vms/git/gitea.nix) — Gitea itself.
- [`nixos/boxes/colony/vms/git/gitea-actions.nix`](../../../nixos/boxes/colony/vms/git/gitea-actions.nix) — the Actions runner.
