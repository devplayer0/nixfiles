"""Control VMs run by `my.vms`: consoles, clean stops and live migration.

Each VM's settings come from `/etc/vms/<vm>.json` (or `$VMCTL_CONFIG_DIR`),
written by the module.
"""
import argparse
import asyncio
import json
import os
import subprocess
import sys
import time
from pathlib import Path

from qemu.qmp import ConnectError, ExecInterruptedError, QMPClient

CONFIG_DIR = Path(os.environ.get('VMCTL_CONFIG_DIR', '/etc/vms'))
SOCAT = ('@socat@'
         '/bin/socat')
BRIDGE = ('@iproute2@'
          '/bin/bridge')

# QEMU's default migration bandwidth limit is far below what `hi` can do
MAX_BANDWIDTH = 12_500_000_000
PROGRESS_INTERVAL = 2

# States in which there's no running guest to shut down, so QEMU can just quit
QUIT_STATES = {
    'inmigrate', 'postmigrate', 'prelaunch', 'paused', 'shutdown',
    'guest-panicked',
}


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def load_config(vm):
    path = CONFIG_DIR / f'{vm}.json'
    if not path.exists():
        sys.exit(f'unknown VM {vm!r} (no {path})')

    return json.loads(path.read_text())


def away_marker(cfg):
    return Path(cfg['state']) / 'away'


async def connect(cfg, name):
    client = QMPClient(name)
    await client.connect(cfg['qmp'])
    return client


async def qemu_status(client):
    return (await client.execute('query-status'))['status']


async def quit_qemu(client):
    # QEMU usually exits before it replies, which ends the connection
    try:
        await client.execute('quit')
        await client.disconnect()
    except (EOFError, ConnectionError, ExecInterruptedError):
        pass


async def wait_shutdown(client):
    async for event in client.events:
        if event['event'] == 'SHUTDOWN':
            return


async def poll_status(cfg, name):
    """Query QEMU's status on a fresh connection; None if it isn't listening.

    QEMU's QMP socket serves one client at a time, so anything that waits
    must not hold it.
    """
    try:
        client = await connect(cfg, name)
    except ConnectError:
        return None

    status = await qemu_status(client)
    await client.disconnect()
    return status


async def set_up_migration(client, mig):
    """Settings that must match on both sides of a migration."""
    channels = mig['multifdChannels']
    await client.execute('migrate-set-capabilities', {'capabilities': [
        {'capability': 'multifd', 'state': channels is not None},
    ]})
    if channels is not None:
        await client.execute(
            'migrate-set-parameters', {'multifd-channels': channels})


async def migrate(client, cfg):
    """Migrate the running guest to the peer's standby.

    Returns True once the migration has completed.
    """
    mig = cfg['migration']
    uri = f"tcp:{mig['peer']}:{mig['port']}"

    # At home, mark the guest away first: that stops a fresh boot here until
    # it's back
    marker = away_marker(cfg) if cfg['home'] else None
    if marker is not None:
        marker.touch()

    await set_up_migration(client, mig)
    await client.execute(
        'migrate-set-parameters', {'max-bandwidth': MAX_BANDWIDTH})
    log(f'migrating to {uri}')
    start = time.monotonic()
    await client.execute('migrate', {'uri': uri})

    last = 0.0
    while True:
        info = await client.execute('query-migrate')
        status = info.get('status')
        if status == 'completed':
            break

        if status in ('failed', 'cancelled'):
            if marker is not None:
                marker.unlink(missing_ok=True)
            reason = info.get('error-desc', 'no reason given')
            log(f'migration {status}: {reason}')
            return False

        now = time.monotonic()
        ram = info.get('ram')
        if ram and now - last >= PROGRESS_INTERVAL:
            last = now
            log(f"{status}: {ram['transferred'] / 2**30:.1f} GiB sent, "
                f"{ram['remaining'] / 2**30:.1f} GiB left, "
                f"{ram['mbps'] / 1000:.1f} Gbit/s, "
                f"{ram.get('dirty-pages-rate', 0)} dirty pages/s")

        await asyncio.sleep(0.2)

    ram = info.get('ram', {})
    log(f'completed in {time.monotonic() - start:.1f} s: '
        f"QEMU total {info.get('total-time')} ms, "
        f"setup {info.get('setup-time')} ms, "
        f"downtime {info.get('downtime')} ms, "
        f"{ram.get('transferred', 0) / 2**30:.1f} GiB sent")
    return True


async def cmd_migrate(args):
    cfg = load_config(args.vm)
    if cfg['migration'] is None:
        sys.exit(f'{args.vm} is not migratable')

    client = await connect(cfg, 'vmctl-migrate')
    status = await qemu_status(client)
    if status != 'running':
        await client.disconnect()
        sys.exit(f'{args.vm} is {status}, not running')

    ok = await migrate(client, cfg)
    await client.disconnect()
    if not ok:
        sys.exit(1)

    # Stopping finds the source QEMU in `postmigrate` and just quits it; the VM
    # comes back waiting for the guest to return
    subprocess.run(['systemctl', 'restart', f'vm@{args.vm}.service'],
                   check=True)


async def cmd_listen(args):
    """Start a standby (`-incoming defer`) listening for the guest."""
    cfg = load_config(args.vm)
    mig = cfg['migration']
    client = await connect(cfg, 'vmctl-listen')

    status = await qemu_status(client)
    if status != 'inmigrate':
        await client.disconnect()
        return

    await set_up_migration(client, mig)
    uri = f"tcp:{mig['address']}:{mig['port']}"
    await client.execute('migrate-incoming', {'uri': uri})
    await client.disconnect()
    log(f'{args.vm} is waiting for the guest on {uri}')


async def cmd_stop(args):
    # Called as `ExecStop=`; no `MAINPID` means QEMU already exited on its own
    if 'MAINPID' not in os.environ:
        return

    cfg = load_config(args.vm)
    client = await connect(cfg, 'vmctl-stop')
    status = await qemu_status(client)

    if status in QUIT_STATES:
        log(f'{args.vm} is {status}, quitting')
        await quit_qemu(client)
        return

    # Away from home, hand the guest back rather than shutting it down
    if cfg['migration'] is not None and not cfg['home']:
        if await migrate(client, cfg):
            await quit_qemu(client)
            return

        log('migration failed; shutting the guest down instead')

    if cfg['shutdownTimeout'] is None:
        log(f'{args.vm} is {status}, quitting')
        await quit_qemu(client)
        return

    log(f'{args.vm} is {status}, shutting the guest down')
    await client.execute('system_powerdown')
    timeout = cfg['shutdownTimeout']
    try:
        await asyncio.wait_for(wait_shutdown(client), timeout)
    except asyncio.TimeoutError:
        log(f"{args.vm} didn't shut down within {timeout} s, quitting")
        await quit_qemu(client)
        return

    await client.disconnect()


async def cmd_await_arrival(args):
    """Wait for the guest to run here, freshly booted or migrated in.

    Then clear the away marker (at home) and add the guest's FDB entries.
    """
    cfg = load_config(args.vm)

    while await poll_status(cfg, 'vmctl-arrival') != 'running':
        await asyncio.sleep(2)

    if cfg['home']:
        away_marker(cfg).unlink(missing_ok=True)

    for entry in cfg['fdb']:
        subprocess.run([BRIDGE, 'fdb', 'replace', entry['mac'],
                        'dev', entry['dev'], 'self'], check=True)

    log(f'{args.vm} is running here')


async def cmd_console(args):
    cfg = load_config(args.vm)
    sock = cfg[args.socket]
    if not Path(sock).exists():
        sys.exit(f'{args.vm} is not running (no {sock})')

    log('Exit with C-]')
    os.execv(SOCAT, ['socat', '-,rawer,escape=0x1d', f'UNIX-CONNECT:{sock}'])


async def cmd_status(args):
    cfg = load_config(args.vm)
    status = await poll_status(cfg, 'vmctl-status')

    print(f"qemu: {status or 'not running'}")
    if cfg['migration'] is not None and cfg['home']:
        print(f"away: {'yes' if away_marker(cfg).exists() else 'no'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = parser.add_subparsers(required=True)

    for name, func, help_text, defaults in [
        ('tty', cmd_console,
         "attach to the guest's serial console", {'socket': 'tty'}),
        ('monitor', cmd_console,
         "attach to QEMU's monitor", {'socket': 'monitor'}),
        ('status', cmd_status,
         "show QEMU's state and whether the guest is away", {}),
        ('migrate', cmd_migrate,
         "live-migrate the running guest to the peer's standby", {}),
        ('listen', cmd_listen,
         "start a standby listening for the guest", {}),
        ('stop', cmd_stop,
         "stop the VM (used as the unit's `ExecStop=`)", {}),
        ('await-arrival', cmd_await_arrival,
         'clear the away marker once the guest runs here', {}),
    ]:
        p = sub.add_parser(name, help=help_text)
        p.add_argument('vm')
        p.set_defaults(func=func, **defaults)

    args = parser.parse_args()
    asyncio.run(args.func(args))


if __name__ == '__main__':
    main()
