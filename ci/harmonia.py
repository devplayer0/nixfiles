"""Helpers for pushing to and rooting paths in the Harmonia cache."""

import os
import struct
import subprocess
from pathlib import Path


PUSH = "ci/push-to-cache.sh"
NIX_EXPORT_MAGIC = 0x4558494E  # "NIXE"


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
