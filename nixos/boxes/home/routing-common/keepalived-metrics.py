"""Export Keepalived VRRP VIP ownership and WAN status for node_exporter.

Usage: keepalived-metrics <vips-spec.json> <output.prom>

`vips-spec.json` maps each VRRP instance name to a list of
`{"iface": ..., "address": ...}` entries expected on that router when it
is MASTER for that instance.
"""

import ipaddress
import json
import subprocess
import sys
from pathlib import Path

IPAddr = ipaddress.IPv4Address | ipaddress.IPv6Address


def escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def unit_active(unit: str) -> int:
    proc = subprocess.run(
        ["systemctl", "is-active", "--quiet", unit],
        check=False,
    )
    return 1 if proc.returncode == 0 else 0


def interface_addresses() -> dict[str, set[IPAddr]]:
    proc = subprocess.run(
        ["ip", "-j", "addr", "show"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0 or not proc.stdout.strip():
        return {}

    by_iface: dict[str, set[IPAddr]] = {}
    for iface in json.loads(proc.stdout):
        name = iface.get("ifname")
        if not name:
            continue

        addrs = by_iface.setdefault(name, set())
        for info in iface.get("addr_info", []):
            local = info.get("local")
            if not local:
                continue
            try:
                addrs.add(ipaddress.ip_address(local))
            except ValueError:
                pass
    return by_iface


def write_atomic(path: Path, lines: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    tmp.replace(path)


def main() -> int:
    if len(sys.argv) != 3:
        print(
            f"usage: {sys.argv[0]} <vips-spec.json> <output.prom>",
            file=sys.stderr,
        )
        return 2

    spec_text = Path(sys.argv[1]).read_text(encoding="utf-8")
    spec: dict[str, list[dict[str, str]]] = json.loads(spec_text)
    out = Path(sys.argv[2])

    by_iface = interface_addresses()

    master_samples: list[str] = []
    present_samples: list[str] = []
    expected_samples: list[str] = []

    for instance, entries in sorted(spec.items()):
        expected = len(entries)
        present = sum(
            1
            for entry in entries
            if ipaddress.ip_address(entry["address"])
            in by_iface.get(entry["iface"], set())
        )
        is_master = 1 if expected > 0 and present == expected else 0
        lbl = f'instance="{escape_label(instance)}"'

        master_samples.append(f"keepalived_vrrp_master{{{lbl}}} {is_master}")
        present_samples.append(
            f"keepalived_vrrp_vips_present{{{lbl}}} {present}"
        )
        expected_samples.append(
            f"keepalived_vrrp_vips_expected{{{lbl}}} {expected}"
        )

    lines = [
        (
            "# HELP keepalived_up "
            "Whether keepalived.service is active (1=active, 0=inactive)."
        ),
        "# TYPE keepalived_up gauge",
        f"keepalived_up {unit_active('keepalived.service')}",
        (
            "# HELP keepalived_vrrp_master Whether this router holds every "
            "VIP for the VRRP instance (1=master, 0=backup)."
        ),
        "# TYPE keepalived_vrrp_master gauge",
        *master_samples,
        (
            "# HELP keepalived_vrrp_vips_present Number of expected VRRP VIPs "
            "currently present on their interfaces."
        ),
        "# TYPE keepalived_vrrp_vips_present gauge",
        *present_samples,
        (
            "# HELP keepalived_vrrp_vips_expected Total number of VRRP VIPs "
            "configured for the VRRP instance."
        ),
        "# TYPE keepalived_vrrp_vips_expected gauge",
        *expected_samples,
        (
            "# HELP home_router_wan_online Whether wan-online.target is "
            "active on this router (1=online, 0=offline)."
        ),
        "# TYPE home_router_wan_online gauge",
        f"home_router_wan_online {unit_active('wan-online.target')}",
    ]

    write_atomic(out, lines)
    return 0


if __name__ == "__main__":
    sys.exit(main())
