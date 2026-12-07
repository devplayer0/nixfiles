"""Patch upstream Grafana.com dashboard JSONs for file provisioning.

Usage: patch-dashboard [--patch <script.py>] <name> <in.json> <out.json>

Applies generic provisioning fixes (datasource UIDs, default `All` query
variables, fallback dashboard UID) and optionally invokes `patch(data,
map_strings=map_strings)` from the given Python fragment.
"""

import argparse
import importlib.util
import json
import re
import sys
from pathlib import Path
from typing import Any, Callable

DS_REF = {"type": "prometheus", "uid": "victoriametrics"}
DS_PLACEHOLDER_RE = re.compile(r"\$\{DS_[A-Za-z0-9_-]+\}")


def map_strings(obj: Any, fn: Callable[[str], str]) -> Any:
    if isinstance(obj, dict):
        return {k: map_strings(v, fn) for k, v in obj.items()}
    if isinstance(obj, list):
        return [map_strings(v, fn) for v in obj]
    if isinstance(obj, str):
        return fn(obj)
    return obj


def replace_ds_placeholders(obj: Any) -> Any:
    if isinstance(obj, dict):
        out: dict[str, Any] = {}
        for k, v in obj.items():
            if k == "datasource":
                if isinstance(v, str) and DS_PLACEHOLDER_RE.fullmatch(v):
                    out[k] = dict(DS_REF)
                    continue
                if v is None and (
                    "targets" in obj or obj.get("type") == "query"
                ):
                    out[k] = dict(DS_REF)
                    continue
            out[k] = replace_ds_placeholders(v)
        return out

    if isinstance(obj, list):
        return [replace_ds_placeholders(item) for item in obj]

    if isinstance(obj, str):
        return DS_PLACEHOLDER_RE.sub("victoriametrics", obj)

    return obj


def normalize_query_vars(data: dict[str, Any]) -> None:
    templating = data.get("templating")
    if not isinstance(templating, dict):
        return

    for var in templating.get("list", []):
        if var.get("type") != "query":
            continue
        if var.get("includeAll") and not var.get("allValue"):
            var["allValue"] = ".*"
        if var.get("includeAll") and not var.get("current"):
            var["current"] = {
                "selected": True,
                "text": ["All"] if var.get("multi") else "All",
                "value": ["$__all"] if var.get("multi") else "$__all",
            }


def apply_patch_script(path: Path, data: dict[str, Any]) -> dict[str, Any]:
    spec = importlib.util.spec_from_file_location("dashboard_patch", path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"cannot load patch module: {path}")

    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.patch(data, map_strings=map_strings)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--patch", type=Path, default=None)
    parser.add_argument("name")
    parser.add_argument("src", type=Path)
    parser.add_argument("dst", type=Path)
    args = parser.parse_args()

    data = json.loads(args.src.read_text(encoding="utf-8"))

    data = replace_ds_placeholders(data)
    if args.patch is not None:
        data = apply_patch_script(args.patch, data)
    normalize_query_vars(data)

    if not data.get("uid"):
        data["uid"] = f"std-{Path(args.name).stem}"

    rendered = json.dumps(data, indent=2) + "\n"
    if "${DS_" in rendered:
        print(
            f"error: unresolved ${{DS_*}} placeholder in {args.name}",
            file=sys.stderr,
        )
        return 1

    args.dst.write_text(rendered, encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
