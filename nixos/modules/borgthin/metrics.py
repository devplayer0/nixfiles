"""Run a borgthin job and record Prometheus textfile metrics, or restore them.

Usage:
  borgthin-metrics run <job> <state-dir> <textfile-dir> -- <command...>
  borgthin-metrics restore <state-dir> <textfile-dir>
"""

import shutil
import subprocess
import sys
import time
from pathlib import Path


def escape_label(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def write_atomic(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    tmp.replace(path)


def read_last_success(state_file: Path) -> str | None:
    if not state_file.is_file():
        return None

    for line in state_file.read_text(encoding="utf-8").splitlines():
        if line.startswith("borgthin_job_last_success_timestamp_seconds{"):
            parts = line.split()
            if len(parts) >= 2:
                return parts[1]
    return None


def restore(state_dir: Path, textfile_dir: Path) -> int:
    if not state_dir.is_dir():
        return 0

    textfile_dir.mkdir(parents=True, exist_ok=True)
    for src in sorted(state_dir.glob("metrics-*.prom")):
        job = src.name.removeprefix("metrics-")
        dst = textfile_dir / f"borgthin-{job}"
        tmp = dst.with_name(dst.name + ".tmp")
        shutil.copyfile(src, tmp)
        tmp.replace(dst)
    return 0


def run_job(
    job: str,
    state_dir: Path,
    textfile_dir: Path,
    cmd: list[str],
) -> int:
    state_file = state_dir / f"metrics-{job}.prom"
    started = time.monotonic()

    rc = subprocess.run(cmd, check=False).returncode

    duration = time.monotonic() - started
    finished = int(time.time())
    last_success = str(finished) if rc == 0 else read_last_success(state_file)

    label = f'job="{escape_label(job)}"'
    lines = [
        (
            "# HELP borgthin_job_last_run_timestamp_seconds "
            "Unix timestamp when the borgthin job last finished."
        ),
        "# TYPE borgthin_job_last_run_timestamp_seconds gauge",
        f"borgthin_job_last_run_timestamp_seconds{{{label}}} {finished}",
        (
            "# HELP borgthin_job_last_duration_seconds "
            "Duration of the last borgthin job run in seconds."
        ),
        "# TYPE borgthin_job_last_duration_seconds gauge",
        f"borgthin_job_last_duration_seconds{{{label}}} {duration:.3f}",
        (
            "# HELP borgthin_job_last_exit_code "
            "Exit status of the last borgthin job run."
        ),
        "# TYPE borgthin_job_last_exit_code gauge",
        f"borgthin_job_last_exit_code{{{label}}} {rc}",
    ]
    if last_success is not None:
        lines.extend([
            (
                "# HELP borgthin_job_last_success_timestamp_seconds "
                "Unix timestamp of the last successful borgthin job run."
            ),
            "# TYPE borgthin_job_last_success_timestamp_seconds gauge",
            (
                "borgthin_job_last_success_timestamp_seconds"
                f"{{{label}}} {last_success}"
            ),
        ])

    payload = "\n".join(lines) + "\n"
    write_atomic(state_file, payload)
    write_atomic(textfile_dir / f"borgthin-{job}.prom", payload)

    return rc


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2

    mode = sys.argv[1]
    if mode == "restore" and len(sys.argv) == 4:
        return restore(Path(sys.argv[2]), Path(sys.argv[3]))

    if mode == "run" and "--" in sys.argv:
        sep = sys.argv.index("--")
        if sep == 5 and sep + 1 < len(sys.argv):
            return run_job(
                sys.argv[2],
                Path(sys.argv[3]),
                Path(sys.argv[4]),
                sys.argv[sep + 1:],
            )

    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
