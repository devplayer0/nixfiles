"""Configure an ephemeral CI runner from OpenStack instance metadata.

Reads user-data and network data from a config drive, or from the metadata
service when there is none. Adds the static IPv6 configuration OpenStack
providers hand out only through metadata, then registers an ephemeral Gitea
Actions runner with the registration token from user-data. The token never
reaches the runner's user.

User-data is a JSON object:

    {
      "url": "https://git.example.com",
      "token": "<runner registration token>",
      "name": "<runner name>",
      "labels": ["<label>:host", ...]
    }
"""
import argparse
import ipaddress
import json
import os
import pwd
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

CONFIG_DRIVE = "/dev/disk/by-label/config-2"
METADATA_URL = "http://169.254.169.254/openstack/latest"
METADATA_TIMEOUT = 60


def log(msg):
    with open("/proc/uptime") as f:
        uptime = float(f.read().split()[0])
    print(f"[{uptime:7.2f}s] {msg}", flush=True)


def read_config_drive():
    with tempfile.TemporaryDirectory() as mnt:
        subprocess.run(["mount", "-o", "ro", CONFIG_DRIVE, mnt], check=True)
        try:
            files = {}
            for name in ("user_data", "network_data.json"):
                path = os.path.join(mnt, "openstack", "latest", name)
                if os.path.exists(path):
                    with open(path) as f:
                        files[name] = f.read()
            return files
        finally:
            subprocess.run(["umount", mnt], check=True)


def fetch(url):
    try:
        with urllib.request.urlopen(url, timeout=5) as r:
            return r.read().decode()
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise


def read_metadata_service():
    deadline = time.monotonic() + METADATA_TIMEOUT
    while True:
        try:
            files = {}
            for name in ("user_data", "network_data.json"):
                data = fetch(f"{METADATA_URL}/{name}")
                if data is not None:
                    files[name] = data
            return files
        except (urllib.error.URLError, OSError) as e:
            if time.monotonic() > deadline:
                raise
            log(f"Metadata service not ready ({e}), retrying")
            time.sleep(1)


def prefix_length(netmask):
    """Prefix length of an IPv6 netmask given as an address or a length."""
    if ":" not in str(netmask):
        return int(netmask)
    return bin(int(ipaddress.IPv6Address(netmask))).count("1")


def ipv6_dropin(network_data):
    """Render a networkd drop-in for the static IPv6 networks in metadata."""
    addresses = []
    routes = []
    for net in network_data.get("networks", []):
        if net.get("type") != "ipv6":
            continue

        prefix = prefix_length(net["netmask"])
        addresses.append(f"{net['ip_address']}/{prefix}")
        for route in net.get("routes", []):
            dest = f"{route['network']}/{prefix_length(route['netmask'])}"
            routes.append((dest, route["gateway"]))

    if not addresses:
        return None

    lines = ["[Network]"] + [f"Address={a}" for a in addresses]
    for dest, gateway in routes:
        # Some providers' gateways sit outside the instance's prefix
        lines += ["", "[Route]", f"Destination={dest}",
                  f"Gateway={gateway}", "GatewayOnLink=yes"]
    return "\n".join(lines) + "\n"


def configure_ipv6(network_data, network_unit):
    dropin = ipv6_dropin(network_data)
    if dropin is None:
        log("No static IPv6 configuration in metadata")
        return

    path = f"/run/systemd/network/{network_unit}.d"
    os.makedirs(path, exist_ok=True)
    with open(f"{path}/50-metadata-ipv6.conf", "w") as f:
        f.write(dropin)
    subprocess.run(["networkctl", "reload"], check=True)
    log("Applied static IPv6 configuration from metadata")


def register(args, user_data):
    user = pwd.getpwnam(args.user)
    runner_file = os.path.join(args.state, ".runner")

    with tempfile.NamedTemporaryFile("w", dir="/run") as token:
        token.write(user_data["token"])
        token.flush()
        subprocess.run([
            args.runner, "register", "--no-interactive", "--ephemeral",
            "--instance", user_data["url"],
            "--token-file", token.name,
            "--name", user_data["name"],
            "--labels", ",".join(user_data["labels"]),
            "--config", args.config,
        ], cwd=args.state, check=True)

    os.chown(runner_file, user.pw_uid, user.pw_gid)
    os.chmod(runner_file, 0o600)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runner", required=True,
                        help="act_runner executable")
    parser.add_argument("--config", required=True,
                        help="act_runner config file")
    parser.add_argument("--state", required=True,
                        help="Runner state directory")
    parser.add_argument("--user", required=True,
                        help="User the runner daemon runs as")
    parser.add_argument("--network-unit", required=True,
                        help="networkd unit to extend with IPv6")
    args = parser.parse_args()

    log("Reading instance configuration")
    if os.path.exists(CONFIG_DRIVE):
        files = read_config_drive()
        log("Read config drive")
    else:
        files = read_metadata_service()
        log("Read metadata service")

    if "network_data.json" in files:
        configure_ipv6(json.loads(files["network_data.json"]),
                       args.network_unit)

    if "user_data" not in files:
        sys.exit("No user-data; nothing to register")
    user_data = json.loads(files["user_data"])

    register(args, user_data)
    log(f"Registered runner {user_data['name']}")


if __name__ == "__main__":
    main()
