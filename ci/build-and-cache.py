#!/usr/bin/env python3
"""Evaluate, build and cache every attribute of `.#ci.<system>`.

Then point the cache's `nixfiles` profile at a link farm of the results.
CI_IFD_REQUIRED=true allows import from derivation and runs the flake check
after the builds, when the evaluation-time reference graphs are available.
Expects `nix-eval-jobs` on PATH.
"""

import json
import os
import re
import struct
import subprocess
import sys
from contextlib import contextmanager
from pathlib import Path
from tempfile import TemporaryDirectory


SYSTEM = "x86_64-linux"
PUSH = "ci/push-to-cache.sh"
NIX_EXPORT_MAGIC = 0x4558494E  # "NIXE"

# Every evaluation worker first pays for a shared evaluation of the flake (a
# few GiB), so keep workers alive for several jobs. workers * memory is the
# evaluation budget; it must leave room on the runner for Gitea and for builds
# started by import from derivation.
EVAL_WORKERS = os.environ.get("CI_EVAL_WORKERS", "4")
EVAL_WORKER_MEMORY = os.environ.get("CI_EVAL_WORKER_MEMORY", "6144")

ANSI_ESCAPE = re.compile(r"\x1b\[[0-9;]*m")


@contextmanager
def group(title: str):
    print(f"::group::{title}")
    try:
        yield
    finally:
        print("::endgroup::")


def annotate_error(title: str, message: str):
    # Workflow commands are single lines, so escape multi-line messages
    message = ANSI_ESCAPE.sub("", message)
    for char, escape in (("%", "%25"), ("\r", "%0D"), ("\n", "%0A")):
        message = message.replace(char, escape)

    print(f"::error title={title}::{message}")


def succeeds(*command: str) -> bool:
    return subprocess.run(command).returncode == 0


def evaluate(nix_options: list[str], work: Path) -> tuple[bool, list[dict]]:
    """Evaluate every CI job, returning whether all of them evaluated."""
    result = subprocess.run(
        [
            "nix-eval-jobs", *nix_options,
            "--workers", EVAL_WORKERS, "--max-memory-size", EVAL_WORKER_MEMORY,
            "--gc-roots-dir", str(work / "gc-roots"),
            "--flake", f".#ci.{SYSTEM}",
        ],
        stdout=subprocess.PIPE,
        text=True,
    )
    jobs = [json.loads(line) for line in result.stdout.splitlines() if line]

    ok = result.returncode == 0
    for job in jobs:
        if "error" in job:
            annotate_error(f"Evaluation of {job['attrPath'][0]} failed", job["error"])
            ok = False

    return ok, [job for job in jobs if "error" not in job]


def missing_from_cache(paths: list[str]) -> set[str]:
    """Return the subset of store paths not yet valid in Harmonia."""
    if not paths:
        return set()

    result = subprocess.run(
        [PUSH, "--check-missing"],
        input="\0".join(paths).encode(),
        stdout=subprocess.PIPE,
        check=True,
    )

    return set(result.stdout.decode().splitlines())


def partition_outputs(
    jobs: list[dict], missing: set[str]
) -> tuple[dict[str, str], list[tuple[str, str, str, str | None]]]:
    """Split evaluated outputs into those already in Harmonia and those to build."""
    cached: dict[str, str] = {}
    pending: list[tuple[str, str, str, str | None]] = []

    for job in jobs:
        name = job["attrPath"][0]
        drv = job["drvPath"]
        for output, path in job["outputs"].items():
            key = name if output == "out" else f"{name}.{output}"
            if path is not None and path not in missing:
                cached[key] = path
            else:
                pending.append((drv, output, key, path))

    return cached, pending


def build(pending: list[tuple[str, str, str, str | None]]) -> tuple[bool, dict[str, str]]:
    """Build every pending output, returning whether all built and the built paths."""
    targets = list(dict.fromkeys(f"{drv}^{output}" for drv, output, _, _ in pending))
    ok = succeeds("nix", "build", "--keep-going", "--no-link", *targets)

    built = {}
    for _, _, key, path in pending:
        if path is not None and succeeds("nix-store", "--check-validity", path):
            built[key] = path
        else:
            annotate_error(f"Build of {key} failed", "See the build log above.")
            ok = False

    return ok, built


def _nix_u64(value: int) -> bytes:
    return struct.pack("<Q", value)


def _nix_bytes(data: bytes) -> bytes:
    pad = (-len(data)) % 8
    return _nix_u64(len(data)) + data + (b"\x00" * pad)


def _nix_strings(items: list[str]) -> bytes:
    return _nix_u64(len(items)) + b"".join(_nix_bytes(item.encode()) for item in items)


def link_farm_export(outputs: dict[str, str], work: Path) -> bytes:
    """Build a `nix-store --export` stream for a link farm of all outputs.

    Importing this directly into Harmonia's store records references to every
    output without realizing unchanged closures on the runner.
    """
    farm_dir = work / "ci"
    farm_dir.mkdir()

    for key, path in sorted(outputs.items()):
        link = farm_dir / key
        link.parent.mkdir(parents=True, exist_ok=True)
        os.symlink(path, link)

    out_path = subprocess.check_output(
        ["nix", "store", "add", "--dry-run", "--name", "ci", str(farm_dir)],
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


def main():
    allow_ifd = os.environ.get("CI_IFD_REQUIRED", "false") == "true"
    nix_options = ["--option", "allow-import-from-derivation", str(allow_ifd).lower()]

    with group("Collect cache garbage"):
        subprocess.run([PUSH, "--gc"], check=True)

    with TemporaryDirectory() as work:
        work = Path(work)

        with group("Evaluate"):
            ok, jobs = evaluate(nix_options, work)

        cached: dict[str, str] = {}
        built: dict[str, str] = {}
        if jobs:
            with group("Check cache"):
                candidate_paths = sorted({
                    path
                    for job in jobs
                    for path in job["outputs"].values()
                    if path is not None
                })
                missing = missing_from_cache(candidate_paths)
                cached, pending = partition_outputs(jobs, missing)

                total = len(cached) + len(pending)
                print(f"{len(cached)}/{total} outputs already in Harmonia; building {len(pending)}")
                for _, _, key, _ in pending:
                    print(f"  build: {key}")

            if pending:
                with group("Build"):
                    built_all, built = build(pending)
                ok = ok and built_all

        # Cache whatever built, even when the run fails
        if built:
            with group("Cache"):
                subprocess.run([PUSH, *built.values()], check=True)

        if not ok:
            sys.exit(1)

        if allow_ifd:
            with group("Check flake"):
                subprocess.run(["nix", "flake", "check", *nix_options], check=True)

        with group("Update cache profile"):
            export = link_farm_export(cached | built, work)
            subprocess.run([PUSH, "--update-profile"], input=export, check=True)


if __name__ == "__main__":
    # Keep this script's output in order with its commands'
    sys.stdout.reconfigure(line_buffering=True)
    main()
