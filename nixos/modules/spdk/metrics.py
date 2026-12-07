"""Export SPDK bdev I/O, NVMe SMART health and NVMe-oF metrics.

Usage: spdk-metrics <rpc-socket> <output.prom>
"""

import json
import socket
import sys
from pathlib import Path
from typing import Any


def escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def format_labels(**labels: str) -> str:
    inner = ",".join(f'{k}="{escape_label(v)}"' for k, v in labels.items())
    return f"{{{inner}}}"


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
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    tmp.replace(path)


class SpdkRpc:
    def __init__(self, sock_path: str, timeout: float = 5.0):
        self.sock_path = sock_path
        self.timeout = timeout
        self.sock: socket.socket | None = None
        self.req_id = 0

    def __enter__(self) -> "SpdkRpc":
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.settimeout(self.timeout)
        self.sock.connect(self.sock_path)
        return self

    def __exit__(self, *_: object) -> None:
        if self.sock is not None:
            self.sock.close()
            self.sock = None

    def call(self, method: str, params: dict[str, Any] | None = None) -> Any:
        assert self.sock is not None
        self.req_id += 1

        req: dict[str, Any] = {
            "jsonrpc": "2.0",
            "id": self.req_id,
            "method": method,
        }
        if params is not None:
            req["params"] = params
        self.sock.sendall((json.dumps(req) + "\n").encode("utf-8"))

        decoder = json.JSONDecoder()
        buf = ""
        while True:
            chunk = self.sock.recv(65536)
            if not chunk:
                raise EOFError(f"SPDK RPC closed while waiting for {method}")
            buf += chunk.decode("utf-8")
            stripped = buf.lstrip()
            if not stripped:
                continue
            try:
                obj, _ = decoder.raw_decode(stripped)
            except json.JSONDecodeError:
                continue

            if "error" in obj:
                raise RuntimeError(f"SPDK RPC {method} error: {obj['error']}")
            return obj.get("result")


def collect_bdevs(lines: list[str], iostat: dict[str, Any] | None) -> None:
    bdevs = (iostat or {}).get("bdevs") or []
    if not bdevs:
        return

    tick_rate = float((iostat or {}).get("tick_rate") or 0)
    labeled = [(format_labels(bdev=b["name"]), b) for b in bdevs]

    specs = [
        (
            "spdk_bdev_bytes_read_total",
            "counter",
            "Total bytes read from an SPDK bdev.",
            "bytes_read",
        ),
        (
            "spdk_bdev_bytes_written_total",
            "counter",
            "Total bytes written to an SPDK bdev.",
            "bytes_written",
        ),
        (
            "spdk_bdev_read_ops_total",
            "counter",
            "Total read operations on an SPDK bdev.",
            "num_read_ops",
        ),
        (
            "spdk_bdev_write_ops_total",
            "counter",
            "Total write operations on an SPDK bdev.",
            "num_write_ops",
        ),
        (
            "spdk_bdev_queue_depth",
            "gauge",
            "Current queue depth of an SPDK bdev.",
            "queue_depth",
        ),
    ]
    for name, kind, help_text, field in specs:
        samples = [(lbl, b.get(field, 0)) for lbl, b in labeled]
        add_family(lines, name, kind, help_text, samples)

    if tick_rate > 0:
        read_lat = [
            (lbl, f"{float(b.get('read_latency_ticks', 0)) / tick_rate:.6f}")
            for lbl, b in labeled
        ]
        add_family(
            lines,
            "spdk_bdev_read_latency_seconds_total",
            "counter",
            "Cumulative read I/O latency in seconds.",
            read_lat,
        )

        write_lat = [
            (lbl, f"{float(b.get('write_latency_ticks', 0)) / tick_rate:.6f}")
            for lbl, b in labeled
        ]
        add_family(
            lines,
            "spdk_bdev_write_latency_seconds_total",
            "counter",
            "Cumulative write I/O latency in seconds.",
            write_lat,
        )


def collect_nvme_health(
    lines: list[str],
    health_by_ctrl: dict[str, dict[str, Any]],
) -> None:
    if not health_by_ctrl:
        return

    labeled = [
        (
            format_labels(
                controller=name,
                model=h.get("model_number", ""),
                serial=h.get("serial_number", ""),
            ),
            h,
        )
        for name, h in health_by_ctrl.items()
    ]

    specs = [
        (
            "spdk_nvme_temperature_celsius",
            "gauge",
            "NVMe controller composite temperature in Celsius.",
            "temperature_celsius",
        ),
        (
            "spdk_nvme_available_spare_percent",
            "gauge",
            "NVMe controller available spare capacity percentage.",
            "available_spare_percentage",
        ),
        (
            "spdk_nvme_percentage_used",
            "gauge",
            "NVMe controller percentage of rated endurance used.",
            "percentage_used",
        ),
        (
            "spdk_nvme_critical_warning",
            "gauge",
            "NVMe controller critical warning bitmap.",
            "critical_warning",
        ),
        (
            "spdk_nvme_media_errors_total",
            "counter",
            "NVMe controller media and data integrity errors.",
            "media_errors",
        ),
        (
            "spdk_nvme_error_log_entries_total",
            "counter",
            "NVMe controller error information log entries.",
            "num_err_log_entries",
        ),
        (
            "spdk_nvme_power_on_hours_total",
            "counter",
            "NVMe controller power-on hours.",
            "power_on_hours",
        ),
        (
            "spdk_nvme_unsafe_shutdowns_total",
            "counter",
            "NVMe controller unsafe shutdowns.",
            "unsafe_shutdowns",
        ),
        (
            "spdk_nvme_data_units_read_total",
            "counter",
            "NVMe controller data units read (1 unit = 500000 bytes).",
            "data_units_read",
        ),
        (
            "spdk_nvme_data_units_written_total",
            "counter",
            "NVMe controller data units written (1 unit = 500000 bytes).",
            "data_units_written",
        ),
    ]
    for name, kind, help_text, field in specs:
        samples = [(lbl, h.get(field, 0)) for lbl, h in labeled]
        add_family(lines, name, kind, help_text, samples)


def collect_nvmf(
    lines: list[str],
    subsystems: list[dict[str, Any]] | None,
) -> None:
    nvme_subs = [s for s in (subsystems or []) if s.get("subtype") == "NVMe"]
    if not nvme_subs:
        return

    labeled = [(format_labels(nqn=s.get("nqn", "")), s) for s in nvme_subs]
    add_family(
        lines,
        "spdk_nvmf_subsystem_namespaces",
        "gauge",
        "Number of namespaces exported by an NVMe-oF subsystem.",
        [(lbl, len(s.get("namespaces", []))) for lbl, s in labeled],
    )
    add_family(
        lines,
        "spdk_nvmf_subsystem_listeners",
        "gauge",
        "Number of listeners on an NVMe-oF subsystem.",
        [(lbl, len(s.get("listen_addresses", []))) for lbl, s in labeled],
    )


def main() -> int:
    if len(sys.argv) != 3:
        print(
            f"usage: {sys.argv[0]} <rpc-socket> <output.prom>",
            file=sys.stderr,
        )
        return 2

    sock_path, out_arg = sys.argv[1:3]
    out = Path(out_arg)
    lines: list[str] = []

    rpc_up_help = (
        "Whether the SPDK JSON-RPC socket responded cleanly (1=up, 0=down)."
    )

    try:
        with SpdkRpc(sock_path) as rpc:
            iostat = rpc.call("bdev_get_iostat")
            controllers = rpc.call("bdev_nvme_get_controllers") or []

            health_by_ctrl: dict[str, dict[str, Any]] = {}
            for ctrl in controllers:
                cname = ctrl.get("name")
                if not cname:
                    continue
                try:
                    health_by_ctrl[cname] = rpc.call(
                        "bdev_nvme_get_controller_health_info",
                        {"name": cname},
                    )
                except Exception as exc:
                    print(
                        f"spdk-metrics: health query failed for {cname}: "
                        f"{exc}",
                        file=sys.stderr,
                    )

            try:
                subsystems = rpc.call("nvmf_get_subsystems")
            except Exception as exc:
                print(
                    f"spdk-metrics: nvmf_get_subsystems failed: {exc}",
                    file=sys.stderr,
                )
                subsystems = []
    except Exception as exc:
        print(f"spdk-metrics: RPC failed: {exc}", file=sys.stderr)
        add_family(lines, "spdk_rpc_up", "gauge", rpc_up_help, [("", 0)])
        write_atomic(out, lines)
        return 0

    add_family(lines, "spdk_rpc_up", "gauge", rpc_up_help, [("", 1)])
    collect_bdevs(lines, iostat)
    collect_nvme_health(lines, health_by_ctrl)
    collect_nvmf(lines, subsystems)

    write_atomic(out, lines)
    return 0


if __name__ == "__main__":
    sys.exit(main())
