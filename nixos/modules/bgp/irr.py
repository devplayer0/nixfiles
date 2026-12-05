#!/usr/bin/env python3
"""Fetch IRR prefix lists for BIRD with bgpq4.

Usage: bird-irr <networks.json> <state dir> <bird.conf>

`networks.json` maps each ASN to its AS-set (or several objects separated by spaces). Each
network's lists go to `<state dir>/AS<asn>.conf` as `IRR_AS<asn>_4` and `IRR_AS<asn>_6`. A
network whose objects resolve to nothing keeps its last list, as does one whose list shrinks to
less than half its size, which is more likely a partial answer than a real change (delete the
file to accept it). If BIRD won't parse the config with the new lists, the old ones are put back;
otherwise BIRD is reloaded if it's running.
"""

import json
import subprocess
import sys
from pathlib import Path

# bgpq4 family flag, longest prefix accepted, and a prefix that matches no real route
FAMILIES = {
    "4": ("-4", "24", "0.0.0.0/32"),
    "6": ("-6", "48", "::/128"),
}


def set_name(asn: str, family: str) -> str:
    return f"IRR_AS{asn}_{family}"


def fetch(asn: str, objects: list[str]) -> dict[str, str] | None:
    """bgpq4's BIRD output for each family, or None if a query failed."""
    lists = {}
    for family, (flag, max_len, _) in FAMILIES.items():
        result = subprocess.run(
            ["bgpq4", "-b", "-A", flag, "-R", max_len, "-l", set_name(asn, family), *objects],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            print(f"AS{asn}: bgpq4 failed: {result.stderr.strip()}", file=sys.stderr)
            return None
        lists[family] = result.stdout
    return lists


def render(asn: str, sets: str, lists: dict[str, str]) -> str | None:
    """The include file for a network, or None if nothing is registered at all."""
    # A set that doesn't resolve gives no prefixes rather than an error
    if not any("/" in out for out in lists.values()):
        return None

    lines = [f"# {sets}"]
    for family, (_, _, none) in FAMILIES.items():
        if "/" in lists[family]:
            lines.append("define " + lists[family].rstrip("\n"))
        else:
            # Nothing registered for this family
            lines.append(f"define {set_name(asn, family)} = [ {none} ];")
    return "\n".join(lines) + "\n"


def count(text: str) -> int:
    """The number of prefixes in a network's include file."""
    return text.count("/")


def write(path: Path, text: str):
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text)
    tmp.replace(path)


def main() -> int:
    networks_file, state_dir, bird_conf = sys.argv[1:4]
    networks = json.loads(Path(networks_file).read_text())
    state = Path(state_dir)

    # New text and previous text (None if there was no file) of each list that changed
    changed: dict[Path, tuple[str, str | None]] = {}
    for asn, sets in networks.items():
        lists = fetch(asn, sets.split())
        text = render(asn, sets, lists) if lists is not None else None
        if text is None:
            print(f"AS{asn}: no prefixes from {sets}; keeping the last list", file=sys.stderr)
            continue

        path = state / f"AS{asn}.conf"
        old = path.read_text() if path.exists() else None
        if old is not None and count(text) < count(old) / 2:
            print(
                f"AS{asn}: list shrank from {count(old)} to {count(text)} prefixes; keeping the last list",
                file=sys.stderr,
            )
            continue
        if text != old:
            changed[path] = (text, old)

    if not changed:
        print("No IRR lists changed")
        return 0

    # Swap the new lists in, and put the old ones back if BIRD won't parse the result
    for path, (text, _) in changed.items():
        write(path, text)
    if subprocess.run(["bird", "-p", "-c", bird_conf]).returncode != 0:
        print("BIRD rejected the new lists; restoring the old ones", file=sys.stderr)
        for path, (_, old) in changed.items():
            if old is None:
                path.unlink()
            else:
                write(path, old)
        return 1

    print("Updated IRR lists: " + " ".join(path.stem for path in changed))
    if subprocess.run(["systemctl", "is-active", "-q", "bird"]).returncode == 0:
        subprocess.run(["systemctl", "reload", "bird"], check=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
