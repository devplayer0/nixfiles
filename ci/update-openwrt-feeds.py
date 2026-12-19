#!/usr/bin/env python3
"""Move the openwrt-feeds pin, cache the OpenWrt images' sources and propose the update.

OpenWrt overwrites the packages a feed pin refers to, so this runs as soon as
the pin moves: it fetches and caches the images' inputs while their hashes
still match, then opens the PR. Set OPENWRT_FEEDS_REV to wait for the GitHub
mirror to reach that revision first.
"""

import json
import os
import subprocess
import sys
import time
from pathlib import Path
from tempfile import TemporaryDirectory

from gitea import api, close_pull_request, commit_and_push, find_pull_request
from harmonia import PUSH, link_farm_export


BASE = "master"
BRANCH = "automation/openwrt-feeds"
REF = f"refs/heads/{BRANCH}"
TITLE = "flake: Update openwrt-feeds"
LOCK = Path("flake.lock")
PROFILE = "openwrt-feeds"
SYSTEM = "x86_64-linux"

# How long to wait for the push mirror to reach OPENWRT_FEEDS_REV
MIRROR_ATTEMPTS = 20
MIRROR_DELAY = 30


def git_output(*args: str) -> bytes:
    return subprocess.check_output(["git", *args])


def locked_source(lock: bytes) -> dict[str, str]:
    nodes = json.loads(lock)["nodes"]
    return nodes[nodes["root"]["inputs"]["openwrt-feeds"]]["locked"]


def update_pin() -> bytes:
    """Update the pin, waiting for OPENWRT_FEEDS_REV if one is given."""
    wanted = os.environ.get("OPENWRT_FEEDS_REV") or None

    for attempt in range(1, MIRROR_ATTEMPTS + 1):
        subprocess.run(["nix", "flake", "update", "--refresh", "openwrt-feeds"], check=True)
        lock = LOCK.read_bytes()

        rev = locked_source(lock)["rev"]
        if wanted is None or rev.startswith(wanted):
            return lock

        print(f"openwrt-feeds is at {rev[:12]}, waiting for {wanted[:12]} ({attempt}/{MIRROR_ATTEMPTS})")
        time.sleep(MIRROR_DELAY)

    sys.exit(f"openwrt-feeds never reached {wanted}")


def images() -> list[str]:
    """Return the packages built by `openwrt-feeds.lib.build`, which have a `sources` output."""
    return json.loads(subprocess.check_output([
        "nix", "eval", "--json", f".#packages.{SYSTEM}",
        "--apply", "packages: builtins.filter "
        "(name: builtins.elem \"sources\" (packages.${name}.outputs or [ ])) "
        "(builtins.attrNames packages)",
    ]))


def build(name: str) -> dict[str, str] | None:
    """Build every output of an image, returning them keyed like CI's link farm."""
    result = subprocess.run(
        ["nix", "build", "--no-link", "--json", f".#packages.{SYSTEM}.{name}^*"],
        stdout=subprocess.PIPE,
        text=True,
    )
    if result.returncode != 0:
        print(f"::error title=Build of {name} failed::See the build log above.")
        return None

    outputs = json.loads(result.stdout)[0]["outputs"]
    return {
        name if output == "out" else f"{name}.{output}": path
        for output, path in outputs.items()
    }


def cache(outputs: dict[str, str]) -> None:
    """Push the outputs to Harmonia and root them in their own profile."""
    subprocess.run([PUSH, *outputs.values()], check=True)

    with TemporaryDirectory() as work:
        export = link_farm_export(outputs, Path(work), name=PROFILE)
        subprocess.run([PUSH, "--update-profile", PROFILE], input=export, check=True)


def close_obsolete(pull) -> None:
    if pull is None:
        return

    close_pull_request(pull, f"`{BASE}` already pins the latest openwrt-feeds revision.")


def pull_request_body(base_lock: bytes, proposed_lock: bytes, results: dict[str, bool]) -> str:
    old, new = locked_source(base_lock), locked_source(proposed_lock)
    source = f"`{old['rev'][:12]}` → `{new['rev'][:12]}`"
    if new.get("type") == "github":
        compare = f"https://github.com/{new['owner']}/{new['repo']}/compare/{old['rev']}...{new['rev']}"
        source = f"[{source}]({compare})"

    rows = "\n".join(
        f"| `{name}` | {'Built and cached' if ok else '**Failed**'} |"
        for name, ok in sorted(results.items())
    )

    return (
        f"Updates the `openwrt-feeds` pin ({source}).\n"
        "\n"
        "Each image and its `sources` output (the ImageBuilder, `.apk` packages and indexes) "
        "were built right after the pin moved and are rooted in Harmonia's "
        f"`{PROFILE}` profile, so they stay available after OpenWrt replaces them upstream.\n"
        "\n"
        "| Image | Result |\n"
        "| --- | --- |\n"
        f"{rows}\n"
        "\n"
        "Packages that only a branch adds aren't covered: build that branch's image "
        "(and its `sources`) soon after rebasing onto this pin."
    )


def main() -> None:
    # Capture the tip before building so the lease protects concurrent updates.
    previous = git_output("ls-remote", "origin", REF).decode().partition("\t")[0]
    if previous:
        subprocess.run(["git", "fetch", "--no-tags", "--depth=1", "origin", REF], check=True)

    base_lock = git_output("show", f"HEAD:{LOCK}")
    proposed_lock = update_pin()

    pull = find_pull_request(BRANCH, BASE, "open")
    if proposed_lock == base_lock:
        print("The openwrt-feeds pin is current.")
        close_obsolete(pull)
        return

    results: dict[str, bool] = {}
    cached: dict[str, str] = {}
    for name in images():
        print(f"::group::Build {name}")
        outputs = build(name)
        print("::endgroup::")

        results[name] = outputs is not None
        cached |= outputs or {}

    # Cache whatever built, even if an image failed
    if cached:
        print("::group::Cache")
        cache(cached)
        print("::endgroup::")

    if not previous or git_output("show", f"{previous}:{LOCK}") != proposed_lock:
        commit_and_push([str(LOCK)], REF, previous, TITLE)

    body = pull_request_body(base_lock, proposed_lock, results)
    if pull is None:
        pull = api("pulls", data={"base": BASE, "head": BRANCH, "title": TITLE, "body": body})
    elif pull["body"] != body:
        api(f"pulls/{pull['number']}", method="PATCH", data={"body": body})
    print(f"Update PR {pull['html_url']}")

    if not all(results.values()):
        sys.exit(1)


if __name__ == "__main__":
    # Keep this script's output in order with its commands'
    sys.stdout.reconfigure(line_buffering=True)
    main()
