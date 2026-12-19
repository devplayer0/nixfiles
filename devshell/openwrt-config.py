"""Deploy an OpenWrt box's declarative configuration (see `docs/openwrt-config.md`).

`diff` and `apply` build `.#openwrt-config-<box>` and copy its `apply.uc` and `config.json` to the
box first; every mode then runs the script on the box over its own SSH connection, so `confirm`
always proves the box is still reachable.
"""

import argparse
import json
import subprocess
import sys
from pathlib import Path


DIR = "/etc/nixfiles"
MODES = ["diff", "apply", "confirm", "status", "secret-from-uci"]


def build(box):
    out = subprocess.run(
        ["nix", "build", "--no-link", "--print-out-paths", f".#openwrt-config-{box}"],
        check=True, stdout=subprocess.PIPE, text=True,
    ).stdout.strip()
    return Path(out)


def upload(target, path):
    # A temporary file and a rename, so the box never sees half a file
    remote = f"{DIR}/{path.name}"
    with path.open("rb") as f:
        rc = subprocess.run(
            ["ssh", target, f"mkdir -p {DIR} && cat > {remote}.new && mv {remote}.new {remote}"],
            stdin=f,
        ).returncode
    if rc != 0:
        sys.exit(f"copying {path.name} to {target} failed")


def main():
    parser = argparse.ArgumentParser(prog="openwrt-config", description=__doc__.splitlines()[0])
    parser.add_argument("box")
    parser.add_argument("mode", choices=MODES)
    parser.add_argument("args", nargs="*", help="for secret-from-uci: <name> <uci path>...")
    args = parser.parse_args()

    out = build(args.box)
    target = json.loads((out / "config.json").read_text())["sshTarget"]

    if args.mode in ("diff", "apply"):
        for name in ("apply.uc", "config.json"):
            upload(target, out / name)

    rc = subprocess.run(["ssh", target, "ucode", f"{DIR}/apply.uc", args.mode, *args.args]).returncode
    sys.exit(rc)


if __name__ == "__main__":
    main()
