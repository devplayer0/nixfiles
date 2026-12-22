"""Helpers for pushing to and rooting paths in the Harmonia cache."""

import base64
import os
import re
import shlex
import struct
import subprocess
import time
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Iterator


HOST = "harmonia@object-ctr.ams1.int.nul.ie"
KNOWN_HOSTS = Path(__file__).parent / "known_hosts"
REMOTE_STORE = "/var/lib/harmonia"
PROFILE_DIR = f"{REMOTE_STORE}/nix/var/nix/profiles"
NIX_EXPORT_MAGIC = 0x4558494E  # "NIXE"

# Profiles rooting cached paths: `nixfiles` for the CI build of `master`, `openwrt-feeds` for
# OpenWrt image sources cached when the feed pin moves.
PROFILES = ["nixfiles", "openwrt-feeds"]

# Every generation of a profile stays for `KEEP_ALL_DAYS`, then the newest of each calendar week
# until `KEEP_WEEKLY_DAYS`. Weeks count from the epoch so the choice is stable between runs.
KEEP_ALL_DAYS = 7
KEEP_WEEKLY_DAYS = 60

DAY = 24 * 60 * 60
WEEK = 7 * DAY


def generations_to_delete(generations: dict[int, float], current: int | None, now: float) -> list[int]:
    """Pick the generations (number -> mtime) to delete under the retention schedule."""
    keep = {current}
    newest_in_week: dict[int, int] = {}

    for number, mtime in generations.items():
        age = now - mtime
        if age <= KEEP_ALL_DAYS * DAY:
            keep.add(number)
        elif age <= KEEP_WEEKLY_DAYS * DAY:
            week = int(mtime // WEEK)
            if number > newest_in_week.get(week, -1):
                newest_in_week[week] = number

    keep.update(newest_in_week.values())
    return sorted(set(generations) - keep)


class Cache:
    """Harmonia's store over SSH, sharing one connection between commands."""

    def __init__(self, work: Path):
        key = work / "key"
        key.touch(mode=0o600)
        key.write_bytes(base64.b64decode(os.environ["HARMONIA_SSH_KEY"]))

        self.auth_options = ["-i", str(key), "-o", f"UserKnownHostsFile={KNOWN_HOSTS}"]

        # `nix copy` runs its own control master, so only `run` shares this one. An idle
        # connection goes rather than being kept through long builds.
        self.ssh_options = [
            *self.auth_options,
            "-o", "ControlMaster=auto",
            "-o", f"ControlPath={work}/control",
            "-o", "ControlPersist=60",
        ]

    def close(self):
        subprocess.run(["ssh", *self.ssh_options, "-O", "exit", HOST], stderr=subprocess.DEVNULL)

    # `object` limits CI's key to the commands used here, in its `ci-command.py`
    def run(
        self, *command: str, input: bytes | None = None, capture: bool = False, check: bool = True,
    ) -> subprocess.CompletedProcess:
        """Run a command against the store on the cache's host."""
        remote = shlex.join(["env", "HOME=/run/harmonia", f"NIX_REMOTE={REMOTE_STORE}", *command])
        return subprocess.run(
            ["ssh", *self.ssh_options, HOST, remote],
            input=input,
            stdin=None if input is not None else subprocess.DEVNULL,
            stdout=subprocess.PIPE if capture else None,
            check=check,
        )

    def push(self, paths: list[str]):
        print(f"Pushing {len(paths)} path(s) to cache...")
        subprocess.run(
            ["nix", "copy", "--no-check-sigs", "--to", f"ssh-ng://{HOST}?remote-store={REMOTE_STORE}", *paths],
            # Nix splits these on whitespace, without shell quoting
            env=os.environ | {"NIX_SSHOPTS": " ".join(self.auth_options)},
            check=True,
        )

    def missing(self, paths: list[str]) -> set[str]:
        """Return the subset of store paths not yet valid in the cache."""
        if not paths:
            return set()

        result = self.run(
            "xargs", "-r", "-0", "nix-store", "--check-validity", "--print-invalid",
            input="\0".join(paths).encode(),
            capture=True,
        )
        return set(result.stdout.decode().splitlines())

    def update_profile(self, profile: str, export: bytes):
        """Import a link farm's `nix-store --export` stream and point a profile at it."""
        if profile not in PROFILES:
            raise ValueError(f"Unknown cache profile: {profile}")

        print("Importing link farm...")
        farm = self.run("nix-store", "--import", input=export, capture=True).stdout.decode().strip()
        if not farm:
            raise RuntimeError("nix-store --import returned no store path")

        print(f"Updating profile {profile} to {farm}...")
        self.run("nix-env", "-p", f"{PROFILE_DIR}/{profile}", "--set", farm)

    def list_generations(self, profile: str) -> tuple[dict[int, float], int | None]:
        """A profile's generations (number -> mtime) and its current generation."""
        # Generations point into the logical /nix/store, so only the links themselves are inspected.
        # The profile may not exist yet, which leaves `readlink` with nothing to say.
        current = self.run("readlink", f"{PROFILE_DIR}/{profile}", capture=True, check=False)
        links = self.run(
            "find", PROFILE_DIR, "-maxdepth", "1", "-type", "l",
            "-name", f"{profile}-*-link", "-printf", "%f %T@\\n",
            capture=True,
        )

        link = re.compile(rf"{re.escape(profile)}-(\d+)-link")
        generations = {}
        for line in links.stdout.decode().splitlines():
            name, mtime = line.split(" ")
            if match := link.fullmatch(name):
                generations[int(match.group(1))] = float(mtime)

        match = link.fullmatch(current.stdout.decode().strip())
        return generations, int(match.group(1)) if match else None

    def collect_garbage(self):
        """Thin each profile's generations, then collect what they no longer root."""
        print("Collecting garbage...")
        now = time.time()
        for profile in PROFILES:
            generations, current = self.list_generations(profile)
            delete = generations_to_delete(generations, current, now)
            print(f"{profile}: keeping {len(generations) - len(delete)} of {len(generations)} generations")
            if delete:
                self.run("nix-env", "-p", f"{PROFILE_DIR}/{profile}", "--delete-generations", *map(str, delete))

        self.run("nix-collect-garbage")


@contextmanager
def connect() -> Iterator[Cache]:
    """Connect to the cache with the key in `HARMONIA_SSH_KEY`."""
    with TemporaryDirectory() as work:
        cache = Cache(Path(work))
        try:
            yield cache
        finally:
            cache.close()


def _nix_u64(value: int) -> bytes:
    return struct.pack("<Q", value)


def _nix_bytes(data: bytes) -> bytes:
    pad = (-len(data)) % 8
    return _nix_u64(len(data)) + data + (b"\x00" * pad)


def _nix_strings(items: list[str]) -> bytes:
    return _nix_u64(len(items)) + b"".join(_nix_bytes(item.encode()) for item in items)


def link_farm_export(outputs: dict[str, str], work: Path, name: str = "ci") -> bytes:
    """Build a `nix-store --export` stream for a link farm of all outputs.

    Importing this directly into Harmonia's store records references to every
    output without realizing unchanged closures on the runner.
    """
    farm_dir = work / name
    farm_dir.mkdir()

    for key, path in sorted(outputs.items()):
        link = farm_dir / key
        link.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(path, link)

    out_path = subprocess.check_output(
        ["nix", "store", "add", "--dry-run", "--name", name, str(farm_dir)],
        text=True,
    ).strip()
    nar = subprocess.check_output(["nix-store", "--dump", str(farm_dir)])
    references = sorted(set(outputs.values()))

    # `nix-store --import` wire format: 1, NAR, "NIXE", path, refs, deriver, has_sig(0), 0
    return (
        _nix_u64(1)
        + nar
        + _nix_u64(NIX_EXPORT_MAGIC)
        + _nix_bytes(out_path.encode())
        + _nix_strings(references)
        + _nix_bytes(b"")
        + _nix_u64(0)
        + _nix_u64(0)
    )
