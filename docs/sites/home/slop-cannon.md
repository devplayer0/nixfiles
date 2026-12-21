# slop-cannon

Coding agents (Claude Code and Codex), driven from the phone or a browser through
[Paseo](https://github.com/getpaseo/paseo), running in a VM on [`palace`](palace.md) with root
inside it. It can [live-migrate](#migration) to [`castle`](castle.md) and back.

- **Source:** [`nixos/boxes/home/palace/vms/slop-cannon.nix`](../../../nixos/boxes/home/palace/vms/slop-cannon.nix)
  (the VM itself in [`migratable-vms.nix`](../../../nixos/boxes/home/migratable-vms.nix))
- **Host:** VM on `palace`, visiting `castle` at times
- **nixpkgs:** `mine`

## VM resources

| vCPUs | RAM | Disk | Network |
|---|---|---|---|
| 16c × 2t (overcommitted) | 24 GiB | 512 GiB virtio, NVMe-oF from `cellar` via its host | virtio-net on its host's `lan-untrusted` bridge (VLAN 120) |

`vm@slop-cannon` has a low `CPUWeight` on both hosts, so `cellar`, `river` and `sfh` win under
contention on `palace`, and the desktop on `castle`. `palace` has `kvm_amd` `nested=1`, so the guest has `/dev/kvm`.

## Role

- Runs the Paseo daemon and the agents it starts, as the user `slop-cannon`. Agents have root in
  the VM (`wheel`, passwordless `doas`): nested VMs, kernel modules, system services.
- A normal deploy node (`deploy .#slop-cannon`, `ssh-machine slop-cannon`).
- Everything inside the guest is treated as agent-controlled. The boundaries are outside it:
  the `untrusted` filter on the routers, the VLAN tag on the NIC and the disk connection on
  `palace`. Credentials for deploying or logging into other boxes stay outside the VM, with
  [`slop-broker`](../../slop-broker.md) on `palace`.

## Network assignments

See the consolidated [network assignments](../../networking.md#box-assignments) table (this box:
`slop-cannon`).

## Network

- The only interface, `lan-untrusted`, is a virtio-net device on its host's `lan-untrusted` bridge
  (VLAN 120), rather than a VF, so the VM can [migrate](#migration). The network's `guard`
  (`vm_guard` nftables table) drops frames from it with another source MAC or a VLAN tag, as the
  NIC did for the VF.
- **On `palace`**, the VM's MAC is a static FDB entry on `uplink-dave` (`hostFDB`) while the guest
  runs there, so the ConnectX-4 delivers frames from VFs on the same NIC (such as `river`'s) to the
  PF. `vm-arrival-slop-cannon` adds it once the guest runs and removes it when the VM stops or
  goes back to standby; while the guest is on `castle`, the entry would keep `river`'s frames on
  `palace`.
  See the [virtual Ethernet handoffs](palace.md#virtual-ethernet-handoffs).
- A static `untrusted` address (outside both routers' DHCP pools), MTU 1500. DNS is Cloudflare,
  as `untrusted`'s DHCP and RAs hand out; the routers' resolvers aren't reachable from
  `untrusted`.
- The routers keep `untrusted` to the Internet, except SSH to `palace` for `slop-broker` (see
  [Untrusted clients](../../networking.md#untrusted-clients)). `git.nul.ie` resolves to a colony
  IPv6 address and `paseo-relay.nul.ie` to a home one, which are rejected, so Gitea and the
  Paseo relay fall back to IPv4 immediately. The relay's IPv4 address is a port forward on
  `river`, which `untrusted` may use like the Internet.
- SSH:
  - From `hi` and `lo` through the routers.
  - From the Internet to the VM's public address (a routed /32 on a `pub` dummy interface,
    see [Public addresses on boxes](../../networking.md#public-addresses-on-boxes)) and to
    its IPv6 address.
  - `slop-cannon.h.nul.ie` resolves to the public address, and
    `untrusted.slop-cannon.h.nul.ie` to the `untrusted` one.
- The VM shares layer 2 with other clients on the `untrusted` VLAN.
- `slop net up` adds a TAP per tunnel (`slop-<network>`). The broker's grants filter what
  reaches it, so the VM's firewall accepts everything arriving on `slop-*`.
- Builds use the guest's own Nix daemon and store, behind the same filter.

## Storage

- One virtio disk: GPT with a 2 GiB ESP (partition label `esp`) and an LVM PV in VG `main`.
- `slop-cannon-nix`, `slop-cannon-persist` and `slop-cannon-tmp` are thin LVs in `main/tpool`,
  overcommitted, so space goes to whichever needs it. The pool takes 90% of the VG; LVM grows it
  into the rest at 80% full (`thin_pool_autoextend_threshold`). Watch `lvs` if it gets close.
- The root is `tmproot`; `/tmp` is its own LV, cleaned on boot and mounted with `discard`, so
  agents' scratch files don't use RAM and freed space returns to the pool.
- The disk is `nqn.2016-06.io.spdk:slop-cannon` on [`cellar`](cellar.md), connected by `palace`
  (see [`palace`'s guest disk notes](palace.md#guest-disks-on-cellar)). The guest never speaks NVMe-oF.

## Users and secrets

| User | Purpose |
|---|---|
| `slop-cannon` | Runs Paseo and the agents; `wheel` and `kvm`; locked password, Dev's SSH key; home persisted; UID/GID pinned in `lib.my.c.ids` |
| `dev` | Administration; locked password, Dev's SSH key |

- No `user-passwd.txt` (`my.user.passwordSecret = null`): root belongs to the agents, so the box
  gets no shared secrets. For recovery, attach an installer ISO to the VM by hand; it isn't part
  of the VM, since it would have to exist on both hosts.
- The VM's SSH host key is the age identity for `slop-cannon/paseo.env` and
  `slop-cannon/gitea-token`. Agents can read the host key and decrypt anything encrypted to it.

## Paseo

A daemon (`paseo-server`) that starts and manages agents and serves a WebSocket API to the Paseo
app, the web UI and the `paseo` CLI. Claude Code runs through the Claude Agent SDK, using the
installed `claude` and its claude.ai login; Codex runs through `codex app-server`, and
Antigravity through `agy acp`.

### Service

- The `services.paseo` module from our Paseo fork (flake input `paseo`, imported in
  `nixos/modules/common.nix`).
- The fork, [`dev/paseo`](https://git.nul.ie/dev/paseo), adds support for colocated Jujutsu
  repositories: Jujutsu workspaces, change views and actions in the app, and
  `paseo workspace jj` in the CLI. Each `fork/jujutsu-v<version>` branch carries the fork commits
  on an upstream release; `main` mirrors upstream. The branch's `docs/jujutsu-fork.md` explains
  the controls and how to rebase the fork.
- The fork also compacts an idle Claude agent with a large context shortly before its one-hour
  prompt cache expires, as Claude Code does in a terminal. It is on by default and set with
  `agents.idleCompaction` (see the fork's `public-docs/configuration.md`).
- The daemon's `PATH` has a login shell's order: the setuid wrappers (`doas`), then the user and
  system profiles, whose `jj` it runs. Paseo's module would put the wrappers after the system
  profile, so `slop-cannon.nix` overrides it.
- Runs as `slop-cannon`, so agents use that user's logins and settings, with `~/.paseo` as
  `PASEO_HOME`.
- The daemon password comes from the age secret `slop-cannon/paseo.env`. To read it for a new
  client, follow [Pair a Paseo client](#pair-a-paseo-client).
- The service is not restarted on deploy, so running agents aren't interrupted. Restart it by hand
  (`doas systemctl restart paseo`) to pick up a new config; stopping it stops its agents.
- Startup takes about a minute and a half while bundled plugins load; the daemon answers 503 until
  it is ready.

### Settings

`services.paseo.settings` is rewritten into `~/.paseo/config.json` on every start, so changes made
from the app don't survive a restart. It:

- disables the tools Paseo injects into agents (`daemon.mcp.injectIntoAgents = false`), which would
  let an agent change its own mode, answer its own permission prompts or open terminals;
- requires relay replay protection;
- turns off dictation and voice, which would otherwise download a large local speech model;
- hides providers other than Claude, Codex and Antigravity;
- adds "Claude, bypass permissions", "Codex, full access" and "Antigravity, full access" agent
  profiles. Each provider's default mode is hardcoded upstream (Claude `auto`, Codex
  `auto-review`, Antigravity `full-access`), and profiles are the only way to preset one, so pick
  a profile when starting an agent for the permissive mode.

### Connectivity

- The daemon listens on `127.0.0.1:6767` only. The phone app and the browser reach it through our
  relay on [`doorman`](sfh/containers/doorman.md) (`paseo-relay.nul.ie`).
- Traffic through the relay is end-to-end encrypted between the app and the daemon; the relay sees
  only addresses, timing and sizes. The pairing QR code or link is the trust anchor; treat it like a
  password. Switching relays means re-pairing.
- Push notifications go from the daemon to Expo's push service (`exp.host`), one outbound request
  per notification carrying its text.
- `doorman` serves the static web app on `slop.nul.ie`, from the same Paseo package as the daemon,
  so deploy them together. The daemon's own web UI stays off.

### State

The agent home is backed by `/persist/home/slop-cannon`. It holds the provider logins and
sessions, repos, and `~/.paseo`, which contains the daemon keypair, agent records, projects,
workspaces and Paseo-managed Git worktrees. Paired clients trust that daemon keypair. Claude
sessions live under `~/.claude/projects/` and Codex sessions under `~/.codex/sessions/`.
Antigravity stores its transcripts in `~/.gemini/antigravity-cli/conversations/`. The shared agents
module takes `agy` from the `llm-agents` input. Versions before 1.5.15 pruned saved conversations
beyond the 500 most recent on startup. When Paseo first opens a chat from before its SQLite
timeline was created, it needs the provider's transcript to populate that timeline.

## Repos, worktrees and jj

Repos live under `~/src` as colocated jj clones (see `slop-clone` below). The fork drives them
through `jj`:

- A `local` workspace runs the agent in the checkout itself. Archiving it removes only Paseo's
  record; the folder is kept.
- A new jj workspace is a colocated `jj workspace` under `~/.paseo/worktrees` with its own
  working-copy change. Use it for parallel or unattended agents. Archiving saves the change for
  restore before removing the directory.
- A workspace goes stale when another one rewrites its `@`, typically a `jj git fetch` after its
  pull request is merged. Paseo then offers **Update stale workspace** (`jj workspace
  update-stale`), which keeps edits jj hadn't recorded in a separate change. Run it once the
  workspace's agent is idle, since it changes the files under it.
- Don't run `jj` in a folder while an agent is mid-turn there: jj snapshots its partial edits.

## Terminal access

- The `paseo` CLI talks to the running daemon: `paseo ls`, `paseo logs -f <id>`, `paseo send <id>
  "…"`, `paseo permit ls|allow|deny`. It is command-line only, not a chat interface.
- A session can be taken over in the provider's own TUI by its ID: `claude --resume <session>` in
  the agent's folder, or `codex resume <session>`. `paseo import` goes the other way. This is a
  hand-off, not a shared view: stop the agent in Paseo first and don't type in both.

## Agent permissions

Paseo has the full rights of `slop-cannon`, and `slop-cannon` has root: anyone with the daemon
password or a pairing controls the VM.

- Claude Code, Codex and Antigravity come from the shared `my.agents` home-manager module.
- Claude's user settings deny raw `deploy` and `ssh-machine`, and allow `slop`, since the broker
  asks a human where its policy says so. The checkout's `.keys/` only has the committed public
  keys, so reading it isn't denied. Claude's managed settings
  (`/etc/claude-code/managed-settings.json`) repeat the `deny` rules. All of these match command
  text and live inside the guest, so they steer agents towards `slop` rather than enforce
  anything.
- Agents are permissive by default, since the VM is the boundary and
  [`slop-broker`](../../slop-broker.md) gates everything that needs credentials: Claude starts in
  `bypassPermissions` (the `deny` rules still apply), and Codex runs without approvals or its
  sandbox (`approval_policy = "never"`, `sandbox_mode = "danger-full-access"`). Agents started
  through Paseo use its defaults unless started with one of the profiles above.
- Codex stores its credentials in a file.
- Antigravity defaults to **Full access** in Paseo. **Default** uses Antigravity's approval
  policy for edits and commands. **Accept edits** auto-approves workspace edits and can still
  prompt for commands.

### Privileged operations

Agents ask [`slop-broker`](../../slop-broker.md) on `palace` for anything needing credentials, with
the `slop` command (`my.agents.slop.enable`). It connects over SSH to `palace.h.nul.ie` with a
requester key (age secret `slop-cannon/slop-request.key`, readable by the agent user), so it keeps
working when the VM is on `castle`. `palace`'s host key is pinned in `programs.ssh.knownHosts`.
The agent guide, `slop guide`, is installed as a Claude rule
(`~/.claude/rules/slop.md`) and included in the global `AGENTS.md` for Codex and Antigravity.
The `my.agents.rules.slop-approvals` rule adds the local guidance on waiting for approval
and pausing after expiry to each provider's user-level instructions, including in Paseo sessions.

## SSH and first login

`ssh slop-cannon` (agent user) and `ssh slop-cannon-dev` (`dev`) are the shared aliases, both with
`ForwardAgent=no`. Never forward your SSH agent into the box: agents could use it while you're
logged in. For recovery, use the [VM serial console](../../deployment.md#vm-consoles) for
`slop-cannon` on `palace`.

To set up provider logins and repos on a fresh agent home, connect with `ssh slop-cannon`:

1. `claude auth login` (a full login; `setup-token` tokens are not enough for every feature).
2. `codex login --device-auth`.
3. For Antigravity, run `agy acp --login` over SSH as `slop-cannon`. Sign in with a paid Google
   AI Pro or Ultra account for Gemini 4 Neon. Paseo uses the same token file through the
   provider's `SSH_CONNECTION` setting. Once the service has picked up its config, refresh
   **Settings → Providers → Antigravity** to see the account's models.
4. [Pair a Paseo client](#pair-a-paseo-client).
5. `slop-clone <owner>/<repo>` for each repo. It clones a colocated jj repo over HTTPS into
   `~/src/<repo>` and registers it with Paseo as a local workspace.

## Gitea

Agents reach Gitea as a bot user, with its access token (age secret `slop-cannon/gitea-token`,
scopes `write:repository` and `write:issue`).

- **Git** uses HTTPS: a credential helper for `git.nul.ie` sends the token. Commits are still
  authored as Dev through the shared Git config; the pushes are the bot's.
- **`tea`**, Gitea's CLI, is wrapped to log in with the same token, so agents can open and update
  pull requests.
- **Pull requests:** a rule for every agent (`my.agents.rules.gitea`: a Claude rule, and part of
  the `AGENTS.md` Codex and Antigravity share) makes a pull request from a branch of its own the
  default way to finish a piece of work, and says how with jj and `tea`. A repository's own
  `AGENTS.md` can allow more, such as pushing to its main branch.
- **Issues:** the same rule keeps agents' running notes, plans and handoffs in Gitea issues on
  the repository they're about, rather than in files on branches that go stale. Durable facts
  still go in the repository's docs, and the issue is closed.
- **Access per repo:** where agents should only propose changes (`dev/nixfiles`, `slop-broker`),
  protect the main branch so only Dev pushes and merges. Elsewhere the bot's Write access is
  enough to push directly.
- **Access:** the bot is a collaborator with Write on each repo agents may use. `master` on
  `dev/nixfiles` only takes pushes and merges from Dev (see
  [`slop-broker`](../../slop-broker.md#master-is-protected)).
- **Replacing the token:** make a new one for the bot and put it in the secret with
  `ragenix -e secrets/slop-cannon/gitea-token.age`, then deploy `slop-cannon`.

## Pair a Paseo client

1. On the VM, run `slop-pair` as `slop-cannon`. It prints the QR code, pairing link and
   `PASEO_PASSWORD`. Keep its output private.
2. If you only need the QR code and link, run `paseo daemon pair` as `slop-cannon`. To look up the
   password separately, run `doas cat /run/secrets/slop-cannon/paseo.env` on the VM. You can also
   decrypt it from a repo checkout with access to the dev age key:

   ```sh
   rage --decrypt -i .keys/dev.key secrets/slop-cannon/paseo.env.age
   ```

3. On a phone, scan the QR code from the Paseo app. In a browser, open `https://slop.nul.ie` and
   use the app's paste-pairing-link option. Enter the value after `PASEO_PASSWORD=` when prompted
   and open the paired host. If the browser shows “Password required” after opening the link in
   the address bar, remove that host entry and pair again using the paste dialog.

## Migration

`palace` is the VM's home, but it runs on `castle` whenever `castle` is up (`preferAway`). Once
`castle`'s standby is waiting, it asks `palace` to send the guest over, and keeps asking every
minute; `vmctl pull slop-cannon` on `castle` asks straight away. Stopping it on `castle`,
including at shutdown and before suspend, moves it back; to keep it on `palace` while `castle` is
up, stop `vm@slop-cannon` on `castle`. See
[VM live migration](../../deployment.md#vm-live-migration) for how it works and what guards
against two copies. Both hosts build the VM from one definition in
[`migratable-vms.nix`](../../../nixos/boxes/home/migratable-vms.nix):

- **Requests to `slop-broker`** go over SSH, which works from either host.
- **Network:** virtio-net on each host's `lan-untrusted` bridge rather than a VF, which can't
  migrate.
- **CPU and machine:** a fixed CPU model (`EPYC-v4`, Zen 1 like `palace`, without `xsaves`) and
  machine type (`pc-q35-11.1`) instead of the host's own, so `castle` (Zen 4) can run the same
  guest. Agents keep nested KVM (`svm`).
- **QEMU and firmware** come from one channel (`mine`) on both hosts. Each host keeps its own copy
  of the UEFI variables, so a variable the guest changes while visiting isn't kept at home.
- **Disk:** `cellar` lets both hosts' NQNs connect to the `slop-cannon` subsystem over RDMA. Both
  are connected while `castle` waits in standby; only the host running the guest writes to it.

## Notable config files

- [`nixos/boxes/home/palace/vms/slop-cannon.nix`](../../../nixos/boxes/home/palace/vms/slop-cannon.nix) —
  the box: users, Paseo, Claude settings, `slop-clone`, `slop-pair`, disk layout, network.
- [`nixos/boxes/home/palace/slop-broker.nix`](../../../nixos/boxes/home/palace/slop-broker.nix) —
  the broker's policy for this box.
- [`nixos/boxes/home/migratable-vms.nix`](../../../nixos/boxes/home/migratable-vms.nix) — the VM
  definition both hosts import, including its disk on `cellar` and `castle`'s LVM filter.
- [`nixos/boxes/home/palace/vms/default.nix`](../../../nixos/boxes/home/palace/vms/default.nix) —
  `palace`'s side of the VM: its FDB entry and the wait for `cellar`.
- [`nixos/boxes/home/castle/vms.nix`](../../../nixos/boxes/home/castle/vms.nix) — `castle`'s
  side: the `lan-untrusted` bridge.
- [`nixos/boxes/home/palace/default.nix`](../../../nixos/boxes/home/palace/default.nix) — the
  `lan-untrusted` bridge, the NVMe host ID and the LVM filter.
- [`home-manager/modules/agents/default.nix`](../../../home-manager/modules/agents/default.nix) —
  shared Claude Code and Codex configuration, including the `slop` client and guide.
