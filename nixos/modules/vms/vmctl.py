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
from contextlib import asynccontextmanager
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

# Errors from a QMP connection that QEMU ended, as it does when quitting
QMP_GONE = (EOFError, ConnectionError, ExecInterruptedError)


def log(msg):
    print(msg, file=sys.stderr, flush=True)


def gib(n):
    return f'{n / 2**30:.1f} GiB'


def describe(status):
    return status or 'not running'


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


def describe_completion(info, elapsed):
    """One line on a completed migration, from `query-migrate`."""
    ram = info.get('ram', {})
    sent = ram.get('transferred', 0)
    rate = sent * 8 / elapsed / 1e9 if elapsed else 0
    return (f'completed in {elapsed:.1f} s: {gib(sent)} sent '
            f'(average {rate:.1f} Gbit/s) '
            f"over {ram.get('dirty-sync-count', 0)} passes, "
            f"downtime {info.get('downtime')} ms, "
            f"setup {info.get('setup-time')} ms")


async def qemu_status(client):
    return (await client.execute('query-status'))['status']


async def quit_qemu(client):
    # QEMU usually exits before it replies, which ends the connection
    try:
        await client.execute('quit')
    except QMP_GONE:
        pass


async def wait_shutdown(client):
    async for event in client.events:
        if event['event'] == 'SHUTDOWN':
            return


class VM:
    """A VM as the module describes it in `<CONFIG_DIR>/<name>.json`."""

    def __init__(self, name, cfg):
        self.name = name
        self.cfg = cfg
        self.home = cfg['home']
        self.mig = cfg['migration']
        self.away_marker = Path(cfg['state']) / 'away'

    @classmethod
    def find(cls, name):
        """The VM called `name`, or None if there's no such VM here."""
        if not isinstance(name, str) or '/' in name:
            return None

        path = CONFIG_DIR / f'{name}.json'
        if not path.exists():
            return None

        return cls(name, json.loads(path.read_text()))

    @classmethod
    def load(cls, name):
        vm = cls.find(name)
        if vm is None:
            sys.exit(f'unknown VM {name!r} (nothing in {CONFIG_DIR})')
        return vm

    def require_migration(self):
        if self.mig is None:
            sys.exit(f'{self.name} is not migratable')
        return self.mig

    def is_away(self):
        """Whether the guest is away on the peer (only known at home)."""
        return self.home and self.away_marker.exists()

    @asynccontextmanager
    async def qmp(self, purpose, required=True):
        """A QMP connection to QEMU.

        If QEMU isn't listening, exits when the connection is `required` and
        otherwise gives None. QEMU's QMP socket serves one client at a time,
        so anything that waits must not hold it.
        """
        client = QMPClient(f'vmctl-{purpose}')
        try:
            await client.connect(self.cfg['qmp'])
        except ConnectError:
            if required:
                sys.exit(f'{self.name} is not running (no QMP)')
            yield None
            return

        try:
            yield client
        finally:
            try:
                await client.disconnect()
            except QMP_GONE:
                pass

    async def status(self, purpose='status'):
        """QEMU's status, or None if it isn't running."""
        async with self.qmp(purpose, required=False) as client:
            return None if client is None else await qemu_status(client)

    async def wait_while(self, states, purpose):
        """Poll QEMU's status until it leaves `states`, and return it."""
        while (status := await self.status(purpose)) in states:
            await asyncio.sleep(1)
        return status

    def set_fdb(self, action):
        for entry in self.cfg['fdb']:
            what = f"{action} {entry['mac']} on {entry['dev']}"
            result = subprocess.run(
                [BRIDGE, 'fdb', action, entry['mac'], 'dev', entry['dev'],
                 'self'],
                capture_output=True, text=True)
            if result.returncode == 0:
                log(f'FDB: {what}')
            else:
                log(f'FDB: {what} failed: {result.stderr.strip()}')

    async def set_up_migration(self, client):
        """Settings that must match on both sides of a migration."""
        channels = self.mig['multifdChannels']
        await client.execute('migrate-set-capabilities', {'capabilities': [
            {'capability': 'multifd', 'state': channels is not None},
        ]})
        if channels is not None:
            await client.execute(
                'migrate-set-parameters', {'multifd-channels': channels})

    async def listen(self, client):
        """Have a standby QEMU listen for the guest."""
        await self.set_up_migration(client)
        uri = f"tcp:{self.mig['address']}:{self.mig['port']}"
        await client.execute('migrate-incoming', {'uri': uri})
        log(f'{self.name} is waiting for the guest on {uri}')

    async def migrate(self, client):
        """Migrate the running guest to the peer's standby.

        Returns True once the migration has completed.
        """
        uri = f"tcp:{self.mig['peer']}:{self.mig['port']}"

        # At home, mark the guest away first: that stops a fresh boot here
        # until it's back
        if self.home:
            self.away_marker.touch()

        await self.set_up_migration(client)
        await client.execute(
            'migrate-set-parameters', {'max-bandwidth': MAX_BANDWIDTH})
        channels = self.mig['multifdChannels']
        log(f'migrating {self.name} to {uri} over '
            + (f'{channels} connections' if channels else 'one connection'))
        start = time.monotonic()
        await client.execute('migrate', {'uri': uri})

        last_log = 0.0
        last_status = None
        last_pass = None
        while True:
            info = await client.execute('query-migrate')
            status = info.get('status')
            elapsed = time.monotonic() - start
            if status == 'completed':
                log(describe_completion(info, elapsed))
                return True

            if status in ('failed', 'cancelled'):
                if self.home:
                    self.away_marker.unlink(missing_ok=True)
                reason = info.get('error-desc', 'no reason given')
                log(f'migration {status} after {elapsed:.1f} s: {reason}')
                return False

            # Log every state change and pass, and otherwise every few seconds
            sync = info.get('ram', {}).get('dirty-sync-count')
            if (status != last_status or sync != last_pass
                    or elapsed - last_log >= PROGRESS_INTERVAL):
                log(f'{elapsed:5.1f} s {describe_progress(info)}')
                last_log, last_status, last_pass = elapsed, status, sync

            await asyncio.sleep(0.2)

    def restart(self):
        # Stopping finds the source QEMU in `postmigrate` and just quits it;
        # the VM comes back waiting for the guest to return
        log(f'restarting vm@{self.name} to wait for the guest here')
        subprocess.run(['systemctl', 'restart', f'vm@{self.name}.service'],
                       check=True)


# Requests between hosts, each a line of JSON either way

async def write_message(writer, msg):
    writer.write(json.dumps(msg).encode() + b'\n')
    await writer.drain()


async def read_message(reader):
    """Read one message; raises ValueError if it's malformed."""
    msg = json.loads(await reader.readline())
    if not isinstance(msg, dict):
        raise ValueError('not an object')
    return msg


async def request(vm, op):
    """Make a request about `vm` of its peer, and return the response."""
    reader, writer = await asyncio.open_connection(
        vm.mig['peer'], vm.mig['requestPort'], limit=MAX_MESSAGE)
    try:
        await write_message(writer, {'op': op, 'vm': vm.name})
        return await read_message(reader)
    finally:
        writer.close()
        await writer.wait_closed()


async def ask_to_send(vm):
    """Ask the peer to send the guest here.

    Returns whether it's sending it, and a line on what happened.
    """
    peer = f"{vm.mig['peer']}:{vm.mig['requestPort']}"
    try:
        resp = await asyncio.wait_for(request(vm, 'send'), REQUEST_TIMEOUT)
    except asyncio.TimeoutError:
        return False, f"couldn't ask {peer} for {vm.name}: timed out"
    except OSError as e:
        return False, f"couldn't ask {peer} for {vm.name}: {e.strerror}"
    except ValueError as e:
        return False, f'{peer} gave a bad response: {e}'

    if not resp.get('ok'):
        return False, f"{peer} refused: {resp.get('error')}"
    if resp.get('sending'):
        return True, f'{peer} is sending {vm.name}'
    return False, (f"{peer} isn't sending {vm.name}: it's "
                   f"{describe(resp.get('status'))} there")


async def handle_send(vm, respond):
    """The peer's standby asks for the guest: migrate it there if it's here.

    Answers before migrating, so the peer doesn't wait for the migration.
    """
    peer = vm.mig['peer']
    async with vm.qmp('send', required=False) as client:
        status = None if client is None else await qemu_status(client)
        sending = status == 'running' and not vm.is_away()
        await respond(ok=True, sending=sending, status=status)

        if not sending:
            log(f'{peer} asked for {vm.name}, which is {describe(status)} '
                'here; not sending it')
            return

        log(f'{peer} is waiting for {vm.name}, sending it over')
        if not await vm.migrate(client):
            sys.exit(1)

    vm.restart()


# Requests a peer can make about a VM, by `op`
REQUESTS = {
    'send': handle_send,
}


def check_request(req, addr):
    """The VM a request is about, if we take it from `addr`.

    Otherwise the error to answer with.
    """
    if req.get('op') not in REQUESTS:
        return None, f"unknown op {req.get('op')!r}"

    vm = VM.find(req.get('vm'))
    if vm is None:
        return None, f"unknown VM {req.get('vm')!r}"
    if vm.mig is None or vm.mig['peer'] != addr:
        return None, f'{addr} is not the peer for {vm.name!r}'

    return vm, None


# Commands

async def cmd_status(vm, args):
    print(f'qemu: {describe(await vm.status())}')
    if vm.mig is not None and vm.home:
        print(f"away: {'yes' if vm.is_away() else 'no'}")


async def cmd_console(vm, args):
    sock = vm.cfg[args.socket]
    if not Path(sock).exists():
        sys.exit(f'{vm.name} is not running (no {sock})')

    log('Exit with C-]')
    os.execv(SOCAT, ['socat', '-,rawer,escape=0x1d', f'UNIX-CONNECT:{sock}'])


async def cmd_migrate(vm, args):
    vm.require_migration()
    async with vm.qmp('migrate') as client:
        status = await qemu_status(client)
        if status != 'running':
            sys.exit(f'{vm.name} is {status}, not running')

        if not await vm.migrate(client):
            sys.exit(1)

    vm.restart()


async def cmd_pull(vm, args):
    if vm.require_migration()['requestPort'] is None:
        sys.exit(f'{vm.name} has no peer to ask (no `my.vms.requestPort`)')

    status = await vm.status('pull')
    if status != 'inmigrate':
        sys.exit(f'{vm.name} is {describe(status)} here, '
                 'not waiting for the guest')

    sending, result = await ask_to_send(vm)
    log(result)
    if not sending:
        sys.exit(1)

    start = time.monotonic()
    status = await vm.wait_while({'inmigrate'}, 'pull')
    if status != 'running':
        sys.exit(f'{vm.name} is {describe(status)} here')
    log(f'{vm.name} arrived after {time.monotonic() - start:.1f} s')


async def cmd_serve(vm, args):
    """Answer one request from a peer, on the connection systemd passed us.

    Requests and responses are one line of JSON each: `{"op": ..., "vm":
    ...}`, answered with `{"ok": true, ...}` or `{"ok": false, "error":
    ...}`.
    """
    reader, writer = await asyncio.open_connection(
        sock=socket.socket(fileno=0), limit=MAX_MESSAGE)
    addr = writer.get_extra_info('peername')[0].removeprefix('::ffff:')

    async def respond(**response):
        try:
            await write_message(writer, response)
            writer.close()
            await writer.wait_closed()
        except OSError:
            pass

    try:
        req = await asyncio.wait_for(read_message(reader), REQUEST_TIMEOUT)
    except (asyncio.TimeoutError, OSError, ValueError):
        req, vm, error = None, None, 'malformed request'
    else:
        vm, error = check_request(req, addr)

    if error is not None:
        log(f'refused a request from {addr} ({error}): {req!r}')
        await respond(ok=False, error=error)
        return

    await REQUESTS[req['op']](vm, respond)


async def cmd_listen(vm, args):
    async with vm.qmp('listen') as client:
        if await qemu_status(client) == 'inmigrate':
            await vm.listen(client)


async def cmd_stop(vm, args):
    # Called as `ExecStop=`; no `MAINPID` means QEMU already exited on its own
    if 'MAINPID' not in os.environ:
        return

    async with vm.qmp('stop') as client:
        status = await qemu_status(client)
        if status in QUIT_STATES:
            log(f'{vm.name} is {status}, quitting')
            await quit_qemu(client)
            return

        # Away from home, hand the guest back rather than shutting it down
        if vm.mig is not None and not vm.home:
            log(f'{vm.name} is {status} away from home, migrating it back')
            if await vm.migrate(client):
                await quit_qemu(client)
                return

            log('migration failed; shutting the guest down instead')

        timeout = vm.cfg['shutdownTimeout']
        if timeout is None:
            log(f'{vm.name} is {status}, quitting')
            await quit_qemu(client)
            return

        log(f'{vm.name} is {status}, shutting the guest down')
        await client.execute('system_powerdown')
        try:
            await asyncio.wait_for(wait_shutdown(client), timeout)
        except asyncio.TimeoutError:
            log(f"{vm.name} didn't shut down within {timeout} s, quitting")
            await quit_qemu(client)


async def cmd_await_arrival(vm, args):
    """Wait for the guest to run here, freshly booted or migrated in.

    Then clear the away marker (at home) and add the guest's FDB entries.
    Away from home, a standby for a guest that prefers to be away keeps
    asking home to send it over.
    """
    asking = not vm.home and vm.mig is not None and vm.mig['preferAway']

    start = time.monotonic()
    last = None
    last_ask = None
    asked_at = None
    while (status := await vm.status('arrival')) != 'running':
        if status != last:
            log(f'{vm.name} is {describe(status)}, waiting')
            last = status

        # Log what asking did only when it changes, not every time
        now = time.monotonic()
        if (asking and status == 'inmigrate'
                and (asked_at is None or now - asked_at >= ASK_INTERVAL)):
            asked_at = now
            _, result = await ask_to_send(vm)
            if result != last_ask:
                log(result)
                last_ask = result

        await asyncio.sleep(1)

    how = 'migrated in' if last == 'inmigrate' else 'running'
    log(f'{vm.name} {how} here after {time.monotonic() - start:.0f} s')

    if vm.home:
        vm.away_marker.unlink(missing_ok=True)

    vm.set_fdb('replace')


async def cmd_depart(vm, args):
    vm.set_fdb('del')


# Name, function, one-line help, longer description and extra defaults; a
# `vm` default means the command takes no VM argument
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
    vm = None if args.vm is None else VM.load(args.vm)
    asyncio.run(args.func(vm, args))


if __name__ == '__main__':
    main()
