"""Export LVM volume group, thin-pool and RAID metrics for node_exporter.

Usage: lvm-metrics <output.prom>
"""

import json
import subprocess
import sys
from pathlib import Path


def escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def format_labels(**labels: str) -> str:
    inner = ",".join(f'{k}="{escape_label(v)}"' for k, v in labels.items())
    return f"{{{inner}}}"


def run_lvm_report(cmd: list[str], key: str) -> list[dict]:
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0 or not proc.stdout.strip():
        return []

    return [
        row
        for report in json.loads(proc.stdout).get("report", [])
        for row in report.get(key, [])
    ]


def add_family(
    lines: list[str],
    name: str,
    metric_type: str,
    help_text: str,
    samples: list[tuple[str, str | int | float]],
) -> None:
    if not samples:
        return

    lines.append(f"# HELP {name} {help_text}")
    lines.append(f"# TYPE {name} {metric_type}")
    for labels, value in samples:
        lines.append(f"{name}{labels} {value}")


def write_atomic(path: Path, lines: list[str]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    body = "\n".join(lines) + ("\n" if lines else "")
    tmp.write_text(body, encoding="utf-8")
    tmp.replace(path)


def main() -> int:
    if len(sys.argv) != 2:
        print(f"usage: {sys.argv[0]} <output.prom>", file=sys.stderr)
        return 2

    out = Path(sys.argv[1])
    lines: list[str] = []

    vgs = run_lvm_report(
        [
            "vgs",
            "--reportformat", "json",
            "--units", "b",
            "--nosuffix",
            "-o", "vg_name,vg_size,vg_free",
        ],
        "vg",
    )
    add_family(
        lines,
        "lvm_vg_size_bytes",
        "gauge",
        "Total size of the LVM volume group in bytes.",
        [
            (format_labels(vg=vg["vg_name"]), vg["vg_size"])
            for vg in vgs
            if vg.get("vg_size")
        ],
    )
    add_family(
        lines,
        "lvm_vg_free_bytes",
        "gauge",
        "Free space in the LVM volume group in bytes.",
        [
            (format_labels(vg=vg["vg_name"]), vg["vg_free"])
            for vg in vgs
            if vg.get("vg_free")
        ],
    )

    lv_fields = ",".join([
        "vg_name",
        "lv_name",
        "lv_attr",
        "lv_size",
        "data_percent",
        "metadata_percent",
        "copy_percent",
        "lv_health_status",
    ])
    lvs = run_lvm_report(
        [
            "lvs",
            "--reportformat", "json",
            "--units", "b",
            "--nosuffix",
            "-o", lv_fields,
        ],
        "lv",
    )

    thin_pools = [lv for lv in lvs if lv.get("lv_attr", "").startswith("t")]
    add_family(
        lines,
        "lvm_thin_pool_size_bytes",
        "gauge",
        "Total size of the LVM thin pool in bytes.",
        [
            (
                format_labels(vg=lv["vg_name"], lv=lv["lv_name"]),
                lv["lv_size"],
            )
            for lv in thin_pools
            if lv.get("lv_size")
        ],
    )
    add_family(
        lines,
        "lvm_thin_pool_data_percent",
        "gauge",
        "Used data percentage of the LVM thin pool.",
        [
            (
                format_labels(vg=lv["vg_name"], lv=lv["lv_name"]),
                lv["data_percent"],
            )
            for lv in thin_pools
            if lv.get("data_percent")
        ],
    )
    add_family(
        lines,
        "lvm_thin_pool_metadata_percent",
        "gauge",
        "Used metadata percentage of the LVM thin pool.",
        [
            (
                format_labels(vg=lv["vg_name"], lv=lv["lv_name"]),
                lv["metadata_percent"],
            )
            for lv in thin_pools
            if lv.get("metadata_percent")
        ],
    )

    add_family(
        lines,
        "lvm_raid_sync_percent",
        "gauge",
        "Synchronization percentage of an LVM RAID logical volume.",
        [
            (
                format_labels(vg=lv["vg_name"], lv=lv["lv_name"]),
                lv["copy_percent"],
            )
            for lv in lvs
            if lv.get("copy_percent")
        ],
    )
    add_family(
        lines,
        "lvm_lv_healthy",
        "gauge",
        (
            "Whether the LVM logical volume reports no health issues "
            "(1=healthy, 0=degraded)."
        ),
        [
            (
                format_labels(vg=lv["vg_name"], lv=lv["lv_name"]),
                0 if lv.get("lv_health_status") else 1,
            )
            for lv in lvs
        ],
    )

    write_atomic(out, lines)
    return 0


if __name__ == "__main__":
    sys.exit(main())
