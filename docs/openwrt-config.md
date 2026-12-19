# Declarative OpenWrt configuration

The OpenWrt boxes' UCI configuration can be declared in Nix and applied with an automatic
rollback. The code is in [`openwrt/config/`](../openwrt/config/); each box has its own
`openwrt/<box>/config.nix`, built by the `openwrt-config-<box>` output in
[`openwrt/default.nix`](../openwrt/default.nix).

| Output | Box | Status |
|---|---|---|
| `openwrt-config-fergal` | [fergal](sites/colony/fergal.md) | Applied |
| `openwrt-config-wave` | [wave](sites/home/aps.md#wave-cudy-ax3000-openwrt) | Declared, not applied yet |

This is separate from the [OpenWrt images](deployment.md#openwrt-images). The image fixes the
packages and the config only changes `/etc/config`, so it also works on boxes whose firmware isn't
built here.

## Writing a box config

A box config is a module with these options (see
[`module.nix`](../openwrt/config/module.nix)):

- **`board`** and **`hostname`**: applying refuses to run on a box whose
  `/tmp/sysinfo/board_name` or `system.@system[0].hostname` doesn't match.
- **`sshTarget`**: where `openwrt-config` reaches the box, as `user@host`.
- **`uci.<package>.<type>`**: either an attribute set of named sections or a list of anonymous
  sections.
  - Values are strings, integers, booleans (rendered `'1'`/`'0'`) or lists (UCI `list`).
  - `null` omits an option.
  - `{ secret = "<name>"; }` is filled in on the box from a secret (see below).
- **`files.<path>`**: other files with `text` and `mode`. They can't contain secrets.
- **`rollbackTimeout`**: how long the box waits for a confirmation before it restores the
  previous configuration.

**Each listed package replaces the whole `/etc/config/<package>`.** Anything not declared goes
away, including stock sections. Packages that aren't listed are left alone, so start with the
packages that matter and add others as they are understood.

**Named or anonymous:** within one type, sections are either all named or all anonymous. Where
the box mixes the two, name the anonymous ones. Anonymous sections are compared by their position
(`@zone[0]`), so reordering them shows up as a change.

Copy the starting point from the box with `uci export <package>`, mask the secrets, then translate
it. Iterate with `diff` until only the intended changes remain.

## Deploying

A build holds two files, deployed together to `/etc/nixfiles/` on the box:

- **`config.json`:** the box's declared configuration, pretty-printed so a change reads as a
  short diff. It records the commit it came from.
- **`apply.uc`:** the script that applies it, run by `ucode`, OpenWrt's own scripting language,
  which every current release ships for fw4 and the Wi-Fi scripts. It refuses a `config.json`
  from a different build.

With SSH access to the box, `openwrt-config <box> <mode>` builds and copies both files (for `diff`
and `apply`), then runs `ucode /etc/nixfiles/apply.uc <mode>` over SSH, as `root` at the box's
`sshTarget`:

```sh
openwrt-config <box> diff      # what would change, secrets masked
openwrt-config <box> apply     # install, reload services, start the timer
openwrt-config <box> confirm   # over a new connection, within the timeout
openwrt-config <box> status    # what is applied, anything pending, recent log lines
```

From `slop-cannon`, copy the files with one request, then run the script with a prefix lease, so
`confirm` doesn't need a second approval inside the timeout:

```sh
nix build .#openwrt-config-<box>
slop cp --host result/apply.uc result/config.json root@<address>:/etc/nixfiles/
slop ssh --host root@<address> --lease-prefix 'ucode /etc/nixfiles/apply.uc ' -- \
  ucode /etc/nixfiles/apply.uc apply
slop ssh --host root@<address> -- ucode /etc/nixfiles/apply.uc confirm
```

### On the box

| Path | What |
|---|---|
| `/etc/nixfiles/apply.uc`, `config.json` | The last deployed script and configuration |
| `/etc/nixfiles/applied.json` | The last configuration confirmed or found unchanged |
| `/etc/nixfiles/state/` | An apply waiting for confirmation: the snapshot and what to restore |
| `/etc/nixfiles/rolled-back/` | The last apply that was rolled back |
| `/etc/nixfiles/secrets/` | Secret values (see below) |
| `/etc/init.d/nixfiles-config` | Finishes a pending apply at boot |

`apply` adds `/etc/nixfiles/` to `/etc/sysupgrade.conf`, so all of it survives a flash.

### How the rollback works

- **Staging:** `apply` builds the new packages through UCI's own library in `/tmp`, reads them
  back, and compares them with the box section by section. It stops if nothing changed.
- **Snapshot:** it copies only the files it will change to `/etc/nixfiles/state/`, on flash.
- **Watcher:** it then starts a detached `apply.uc watch` before installing anything, so no change
  goes in without a rollback, even if installing fails partway.
  - The watcher runs `reload_config` once the files are in.
  - If `confirm` doesn't arrive before the timeout, it restores the snapshot and reloads again.
  - It logs to syslog under the tag `nixfiles-config`.
- **`confirm`** opens a new SSH connection after the reload. A change that cuts the box off can't
  be confirmed, so it rolls back.
- **Restarts:** the `init.d` hook runs at boot before the firewall and network start. An apply
  that wasn't confirmed is rolled back there, so services start on the previous configuration.
  One confirmed just before the restart is kept.
- **Leftover state:** `status` reports a pending apply whose watcher isn't running, which blocks
  further applies until it is checked and removed. A restart clears it through the hook.

### Limits

- **Changes reload, not restart.** `reload_config` only reloads services whose config changed.
  Changes that need a reboot (such as switching `wpad` variants) still do.
- **Config only:** packages come from the image, or are installed by hand on boxes whose firmware
  isn't built here.

## Secrets

Secret values live on the box in `/etc/nixfiles/secrets/<name>`, not in this repo.

- **Seeding from the current config:** `openwrt-config <box> secret-from-uci <name> <uci path>...`
  copies values the box already has, without printing them, for example
  `secret-from-uci wlan0 wireless.main5.key`. It needs the files deployed, for example by a
  `diff`.
- **Missing secrets:** `diff` and `apply` refuse to run if a secret the config uses is missing.
- **Masking:** output replaces known secret values with `<secret:name>` and redacts common key
  and password options.

## Gotchas

- **UCI drops sections it can't name.** A section or option name outside `[A-Za-z0-9_]` (types
  may also contain `-`) vanishes on commit without an error, so the build rejects such names.
- **Testing changes locally:** nixpkgs' `ucode` is built without the `uci` module. Add it with
  `ucode.overrideAttrs (o: { buildInputs = o.buildInputs ++ [ libubox uci ]; })`, and run the
  script in a sandbox with BusyBox (including its `start-stop-daemon`) and a `/etc/config`
  imported from the box's `uci export`. The build only checks the syntax.
- **`start-stop-daemon -x` matches any process running that executable.** The watcher is started
  with a pidfile, because otherwise the running `apply`, itself `ucode`, counts as "already
  running".
- **Stock sections disappear.** Declaring a whole package removes OpenWrt's defaults for it, such
  as the stock `wan` firewall zone and its rules, which have nothing to match on an AP.

## Design notes

- **dewclaw:** [dewclaw](https://codeberg.org/c8h4/dewclaw) does the same job with the same config
  layout, and was the model for the boot-time rollback. It isn't used because:
  - It has been archived since September 2026.
  - It installs packages with `opkg`, which current releases have replaced with `apk`, and
    packages belong in the images here anyway.
  - It drives the box from the workstation over a held-open SSH connection, which `slop` can't
    offer.
  - It fills in secrets on the workstation.
- **rpcd's `uci apply`:** its rollback needs a ubus session and doesn't cover files outside UCI.
- **Why `ucode`:** it is the only language besides `sh` that every OpenWrt box already has.
  Python would have to be baked into each image, and running the logic on the workstation instead
  would make each step its own SSH round trip (and `slop` approval).
- **Files on the box rather than a script on stdin:** an approver reviews a short `config.json`
  diff instead of the whole script, one lease covers every mode, and the box keeps a record of
  what it is meant to run.
- The rendered config could later be baked into the images too.
