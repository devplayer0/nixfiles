"""Control VMs run by `my.vms`: consoles, clean stops and live migration.

Each VM's settings come from `/etc/vms/<vm>.json` (or `$VMCTL_CONFIG_DIR`),
written by the module.
"""
import argparse
import asyncio
import json
import os
import socket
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

# How often a standby asks home to send a guest that prefers to be away
ASK_INTERVAL = 60

# Requests between hosts: one line of JSON each way
REQUEST_TIMEOUT = 10
MAX_MESSAGE = 4096

# States in which there's no running guest to shut down, so QEMU can just quit
QUIT_STATES = {
    'inmigrate', 'postmigrate', 'prelaunch', 'paused', 'shutdown',
    'guest-panicked',
}


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def gib(n):
    return f'{n / 2**30:.1f} GiB'


def describe_progress(info):
    """One line on a running migration, from `query-migrate`."""
    ram = info.get('ram')
    if not ram:
        return info['status']

    total = ram['total'] or 1
    page_size = ram.get('page-size', 4096)
    dirty = ram.get('dirty-pages-rate', 0) * page_size / 2**20
    parts = [
        f"pass {ram.get('dirty-sync-count', 0)}",
        f"{gib(ram['transferred'])} sent",
        f"{gib(ram['remaining'])} of {gib(total)} left",
        f"{ram['mbps'] / 1000:.1f} Gbit/s",
        f'dirtying {dirty:.0f} MiB/s',
    ]
    if 'expected-downtime' in info:
        parts.append(f"expected downtime {info['expected-downtime']} ms")

    return f"{info['status']}: " + ', '.join(parts)


def set_fdb(cfg, action):
    for entry in cfg['fdb']:
        cmd = [BRIDGE, 'fdb', action, entry['mac'], 'dev', entry['dev'],
               'self']
        result = subprocess.run(cmd, capture_output=True, text=True)
        if result.returncode == 0:
            log(f"FDB: {action} {entry['mac']} on {entry['dev']}")
        else:
            log(f"FDB: {action} {entry['mac']} on {entry['dev']} failed: "
                f'{result.stderr.strip()}')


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
    channels = mig['multifdChannels']
    log(f'migrating to {uri} over '
        + (f'{channels} connections' if channels else 'one connection'))
    start = time.monotonic()
    await client.execute('migrate', {'uri': uri})

    last_log = 0.0
    last_status = None
    last_pass = None
    while True:
        info = await client.execute('query-migrate')
        status = info.get('status')
        if status == 'completed':
            break

        if status in ('failed', 'cancelled'):
            if marker is not None:
                marker.unlink(missing_ok=True)
            reason = info.get('error-desc', 'no reason given')
            log(f'migration {status} after {time.monotonic() - start:.1f} s: '
                f'{reason}')
            return False

        # Log every state change and pass, and otherwise every few seconds
        now = time.monotonic()
        sync = info.get('ram', {}).get('dirty-sync-count')
        if (status != last_status or sync != last_pass
                or now - last_log >= PROGRESS_INTERVAL):
            log(f'{now - start:5.1f} s {describe_progress(info)}')
            last_log, last_status, last_pass = now, status, sync

        await asyncio.sleep(0.2)

    elapsed = time.monotonic() - start
    ram = info.get('ram', {})
    rate = ram.get('transferred', 0) * 8 / elapsed / 1e9 if elapsed else 0
    log(f'completed in {elapsed:.1f} s: '
        f"{gib(ram.get('transferred', 0))} sent "
        f'(average {rate:.1f} Gbit/s) '
        f"over {ram.get('dirty-sync-count', 0)} passes, "
        f"downtime {info.get('downtime')} ms, "
        f"setup {info.get('setup-time')} ms")
    return True


async def migrate_and_restart(client, cfg, vm):
    ok = await migrate(client, cfg)
    await client.disconnect()
    if not ok:
        sys.exit(1)

    # Stopping finds the source QEMU in `postmigrate` and just quits it; the VM
    # comes back waiting for the guest to return
    log(f'restarting vm@{vm} to wait for the guest here')
    subprocess.run(['systemctl', 'restart', f'vm@{vm}.service'], check=True)


async def cmd_migrate(args):
    cfg = load_config(args.vm)
    if cfg['migration'] is None:
        sys.exit(f'{args.vm} is not migratable')

    client = await connect(cfg, 'vmctl-migrate')
    status = await qemu_status(client)
    if status != 'running':
        await client.disconnect()
        sys.exit(f'{args.vm} is {status}, not running')

    await migrate_and_restart(client, cfg, args.vm)


def read_request(conn):
    """Read a request: one line of JSON. None if it's malformed or slow."""
    conn.settimeout(REQUEST_TIMEOUT)
    try:
        req = json.loads(conn.makefile('rb').readline(MAX_MESSAGE))
    except (OSError, ValueError):
        return None

    return req if isinstance(req, dict) else None


def reply(conn, **response):
    """Answer a request with one line of JSON and end the connection."""
    try:
        conn.sendall(json.dumps(response).encode() + b'\n')
        conn.shutdown(socket.SHUT_RDWR)
    except OSError:
        pass
    conn.close()


async def handle_send(conn, cfg, vm):
    """The peer's standby asks for the guest: migrate it there if it's here.

    Answers before migrating, so the peer doesn't wait for the migration.
    """
    try:
        client = await connect(cfg, 'vmctl-send')
        status = await qemu_status(client)
    except ConnectError:
        client, status = None, None

    sending = status == 'running' and not away_marker(cfg).exists()
    reply(conn, ok=True, sending=sending, status=status)

    peer = cfg['migration']['peer']
    if not sending:
        if client is not None:
            await client.disconnect()
        log(f"{peer} asked for {vm}, which is {status or 'not running'} "
            'here; not sending it')
        return

    log(f'{peer} is waiting for {vm}, sending it over')
    await migrate_and_restart(client, cfg, vm)


# Requests a peer can make about a VM, by `op`
REQUESTS = {
    'send': handle_send,
}


def check_request(req, addr):
    """The VM's config if the request is one we take from `addr`.

    Otherwise the error to answer with.
    """
    if req is None:
        return None, 'malformed request'
    if req.get('op') not in REQUESTS:
        return None, f"unknown op {req.get('op')!r}"

    vm = req.get('vm')
    path = CONFIG_DIR / f'{vm}.json'
    if not isinstance(vm, str) or '/' in vm or not path.exists():
        return None, f'unknown VM {vm!r}'

    cfg = json.loads(path.read_text())
    mig = cfg['migration']
    if mig is None or mig['peer'] != addr:
        return None, f'{addr} is not the peer for {vm!r}'

    return cfg, None


async def cmd_serve(args):
    """Answer one request from a peer, on the connection systemd passed us.

    Requests and responses are one line of JSON each: `{"op": ..., "vm":
    ...}`, answered with `{"ok": true, ...}` or `{"ok": false, "error":
    ...}`.
    """
    conn = socket.socket(fileno=0)
    addr = conn.getpeername()[0].removeprefix('::ffff:')

    req = read_request(conn)
    cfg, error = check_request(req, addr)
    if error is not None:
        log(f'refused a request from {addr} ({error}): {req!r}')
        reply(conn, ok=False, error=error)
        return

    await REQUESTS[req['op']](conn, cfg, req['vm'])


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
        log(f'{args.vm} is {status} away from home, migrating it back')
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


async def request(host, port, req):
    """Send a request to the peer and return its response."""
    reader, writer = await asyncio.open_connection(host, port)
    try:
        writer.write(json.dumps(req).encode() + b'\n')
        await writer.drain()
        line = await reader.readline()
    finally:
        writer.close()
        await writer.wait_closed()

    response = json.loads(line)
    if not isinstance(response, dict):
        raise ValueError('not an object')
    return response


async def ask_to_send(vm, mig):
    """Ask the peer to send the guest here.

    Returns whether it's sending it, and a line on what happened.
    """
    peer, port = mig['peer'], mig['requestPort']
    try:
        resp = await asyncio.wait_for(
            request(peer, port, {'op': 'send', 'vm': vm}), REQUEST_TIMEOUT)
    except asyncio.TimeoutError:
        return False, f"couldn't ask {peer}:{port} for {vm}: timed out"
    except OSError as e:
        return False, f"couldn't ask {peer}:{port} for {vm}: {e.strerror}"
    except ValueError as e:
        return False, f'{peer}:{port} gave a bad response: {e}'

    if not resp.get('ok'):
        return False, f"{peer}:{port} refused: {resp.get('error')}"
    if resp.get('sending'):
        return True, f'{peer} is sending {vm}'
    return False, (f"{peer} isn't sending {vm}: it's "
                   f"{resp.get('status') or 'not running'} there")


async def cmd_pull(args):
    """Ask the peer to send the guest to this host's standby."""
    cfg = load_config(args.vm)
    mig = cfg['migration']
    if mig is None or mig['requestPort'] is None:
        sys.exit(f'{args.vm} has no peer to ask (no `my.vms.requestPort`)')

    status = await poll_status(cfg, 'vmctl-pull')
    if status != 'inmigrate':
        sys.exit(f"{args.vm} is {status or 'not running'} here, "
                 'not waiting for the guest')

    sending, result = await ask_to_send(args.vm, mig)
    log(result)
    if not sending:
        sys.exit(1)

    start = time.monotonic()
    while (status := await poll_status(cfg, 'vmctl-pull')) == 'inmigrate':
        await asyncio.sleep(1)

    if status != 'running':
        sys.exit(f"{args.vm} is {status or 'not running'} here")
    log(f'{args.vm} arrived after {time.monotonic() - start:.1f} s')


async def cmd_await_arrival(args):
    """Wait for the guest to run here, freshly booted or migrated in.

    Then clear the away marker (at home) and add the guest's FDB entries.
    Away from home, a standby for a guest that prefers to be away keeps
    asking home to send it over.
    """
    cfg = load_config(args.vm)
    mig = cfg['migration']
    asking = not cfg['home'] and mig is not None and mig['preferAway']

    start = time.monotonic()
    last = None
    last_ask = None
    asked_at = None
    while (status := await poll_status(cfg, 'vmctl-arrival')) != 'running':
        if status != last:
            log(f"{args.vm} is {status or 'not running'}, waiting")
            last = status

        # Log what asking did only when it changes, not every time
        now = time.monotonic()
        if (asking and status == 'inmigrate'
                and (asked_at is None or now - asked_at >= ASK_INTERVAL)):
            asked_at = now
            _, result = await ask_to_send(args.vm, mig)
            if result != last_ask:
                log(result)
                last_ask = result

        await asyncio.sleep(1)

    how = 'migrated in' if last == 'inmigrate' else 'running'
    log(f'{args.vm} {how} here after {time.monotonic() - start:.0f} s')

    if cfg['home']:
        away_marker(cfg).unlink(missing_ok=True)

    set_fdb(cfg, 'replace')


async def cmd_depart(args):
    """Undo `await-arrival`'s FDB entries as the VM stops or leaves."""
    set_fdb(load_config(args.vm), 'del')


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


# Name, function, one-line help, longer description and extra defaults
COMMANDS = [
    ('status', cmd_status, "show QEMU's state and whether the guest is away",
     'Show the state QEMU reports (e.g. `running`, or `inmigrate` while a '
     'standby waits for the guest), and at home whether the guest is away '
     'on the peer.', {}),
    ('tty', cmd_console, "attach to the guest's serial console",
     "Attach to the guest's serial console. Exit with C-].",
     {'socket': 'tty'}),
    ('monitor', cmd_console, "attach to QEMU's human monitor",
     "Attach to QEMU's human monitor (HMP). Exit with C-].",
     {'socket': 'monitor'}),
    ('migrate', cmd_migrate,
     "live-migrate the running guest to the peer's standby",
     "Live-migrate the guest running here to the peer's standby, logging "
     'progress, then restart the VM here to wait for the guest. At home, '
     'the guest is marked away until it comes back. Run as root.', {}),
    ('pull', cmd_pull, "ask the peer to send the guest to this standby",
     "Ask the peer to migrate the guest to this host's standby, and wait "
     'for it to arrive. Needs `my.vms.requestPort` on both hosts.', {}),
    ('serve', cmd_serve,
     "answer a peer's request (run by `vmctl@.service`)",
     "Answer one request from a peer about a VM, such as `pull`'s, on the "
     'connection from `vmctl.socket`. The VM is named in the request.',
     {'vm': None}),
    ('listen', cmd_listen,
     'start a standby listening for the guest (run by `vm@<vm>`)',
     'Apply the migration settings to a standby QEMU (`-incoming defer`) '
     "and start listening for the guest. Run by the unit's `ExecStartPost=`.",
     {}),
    ('stop', cmd_stop, 'stop the VM (run by `vm@<vm>`)',
     'Stop the VM: quit a QEMU with no running guest, migrate the guest '
     'home when away from home, and otherwise shut the guest down, quitting '
     "QEMU if it takes too long. Run by the unit's `ExecStop=`.", {}),
    ('await-arrival', cmd_await_arrival,
     'note when the guest runs here (run by `vm-arrival-<vm>`)',
     'Wait until the guest runs here, freshly booted or migrated in, then '
     'clear the away marker (at home) and add its FDB entries. A standby '
     'away from home for a VM that prefers to be away asks home to send '
     'the guest meanwhile. Run by `vm-arrival-<vm>.service`.', {}),
    ('depart', cmd_depart,
     "remove the guest's FDB entries (run by `vm-arrival-<vm>`)",
     "Remove the FDB entries `await-arrival` added. Run by "
     "`vm-arrival-<vm>.service` when it stops.", {}),
]


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(
        title='commands', metavar='<command>', required=True)

    for name, func, help_text, description, defaults in COMMANDS:
        p = sub.add_parser(name, help=help_text, description=description)
        if 'vm' not in defaults:
            p.add_argument('vm', help='VM name, as in `my.vms.instances`')
        p.set_defaults(func=func, **defaults)

    vms = sorted(p.stem for p in CONFIG_DIR.glob('*.json'))
    if vms:
        parser.epilog = 'VMs here: ' + ', '.join(vms)

    args = parser.parse_args()
    asyncio.run(args.func(args))


if __name__ == '__main__':
    main()
