#!/usr/bin/env python3
"""Generate the routing policy in our RIPE aut-num object from the BGP sessions.

Collects `my.bgp.rpsl` (the policy each router's sessions imply) from the BGP routers, applies
`lib.my.c.as211024.autNumOverrides`, and renders it as RPSL. The generated policy replaces the
policy attributes (`remarks`, `import`, `export`, `mp-import`, `mp-export`) of the live object
from the RIPE Database; everything else (contacts, maintainers) is kept as it is there.

Prints the whole object, ready to paste into an update in the RIPE Database web UI, or with
`--diff` the changes against the live object (exiting 1 if there are any).
"""

import argparse
import difflib
import json
import subprocess
import sys
import urllib.request

API = "https://rest.db.ripe.net/ripe/aut-num/AS{asn}?unfiltered"
POLICY_ATTRS = {"remarks", "import", "export", "mp-import", "mp-export"}
# Set by the database; an update ignores them
GENERATED_ATTRS = {"created", "last-modified"}
GROUPS = [
    ("upstream", "--- Upstreams ---"),
    ("peer", "--- Direct peering ---"),
    ("routeServer", "--- IXPs ---"),
]


def nix_eval(attr: str):
    out = subprocess.run(
        ["nix", "eval", "--json", attr], check=True, capture_output=True, text=True
    ).stdout
    return json.loads(out)


def attr(name: str, value: str) -> str:
    return f"{name + ':':<16}{value}"


def render_policy(policy: dict, as_set: str) -> list[str]:
    lines = []
    for group, header in GROUPS:
        entries = sorted(
            (e for e in policy.values() if e["group"] == group), key=lambda e: e["name"].lower()
        )
        if not entries:
            continue

        lines.append(attr("remarks", header))
        for e in entries:
            asn = f"AS{e['asn']}"
            lines.append(attr("remarks", f"\\/\\/ {e['name']} \\/\\/"))
            if "ipv4" in e["imports"]:
                lines.append(attr("import", f"from {asn} accept {e['imports']['ipv4']}"))
                lines.append(attr("export", f"to {asn} announce {as_set}"))
            if "ipv6" in e["imports"]:
                lines.append(
                    attr("mp-import", f"afi ipv6.unicast from {asn} accept {e['imports']['ipv6']}")
                )
                lines.append(attr("mp-export", f"afi ipv6.unicast to {asn} announce {as_set}"))
    return lines


def fetch_live(asn: int) -> list[str]:
    req = urllib.request.Request(
        API.format(asn=asn),
        headers={"Accept": "text/plain", "User-Agent": "nixfiles-ripe-aut-num"},
    )
    with urllib.request.urlopen(req, timeout=60) as resp:
        text = resp.read().decode()
    return [l for l in text.splitlines() if l.strip() and l.split(":", 1)[0] not in GENERATED_ATTRS]


def splice(live: list[str], policy: list[str]) -> list[str]:
    """Replace the run of policy attributes in the live object with the generated ones."""
    names = [l.split(":", 1)[0] for l in live]
    first = next(i for i, n in enumerate(names) if n in POLICY_ATTRS)
    last = max(i for i, n in enumerate(names) if n in POLICY_ATTRS)
    return live[:first] + policy + live[last + 1 :]


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="ripe-aut-num",
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter
    )
    parser.add_argument(
        "--diff",
        action="store_true",
        help="show the changes against the live object instead, exiting 1 if there are any",
    )
    parser.add_argument(
        "routers",
        nargs="*",
        metavar="router",
        help="BGP routers to take sessions from (default: lib.my.c.as211024.routers)",
    )
    return parser.parse_args()


def main() -> int:
    args = parse_args()

    c = nix_eval(".#lib.my.c.as211024")
    routers = args.routers or c["routers"]

    policy: dict = {}
    for router in routers:
        policy.update(nix_eval(f".#nixosConfigurations.{router}.config.my.bgp.rpsl"))
    for asn, entry in c["autNumOverrides"].items():
        if entry is None:
            policy.pop(asn, None)
        else:
            policy[asn] = {"asn": int(asn), **entry}

    live = fetch_live(c["asn"])
    generated = splice(live, render_policy(policy, c["asSet"]))

    if not args.diff:
        print("\n".join(generated))
        return 0

    changes = list(
        difflib.unified_diff(live, generated, "RIPE Database", "generated", lineterm="", n=1)
    )
    print("\n".join(changes) if changes else "The aut-num policy is up to date")
    return 1 if changes else 0


if __name__ == "__main__":
    sys.exit(main())
