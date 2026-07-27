"""Unity-compatible report JSON writers."""

from __future__ import annotations

import json
import os
from typing import Any

from . import paths


def write_capture_sidecar(capture: dict[str, Any]) -> str:
    run_id = capture.get("runId") or paths.new_run_id()
    run_dir = paths.ensure_run_dir(run_id)
    path = os.path.join(run_dir, "capture.json")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(capture, f, indent=2)
    return path.replace("\\", "/")


def collect_implicated(violations: list[dict[str, Any]] | None) -> list[str]:
    out: list[str] = []
    seen = set()
    for v in violations or []:
        for a in v.get("implicatedAssets") or []:
            if a and a not in seen:
                seen.add(a)
                out.append(a)
    return out


def write_report(report: dict[str, Any]) -> str:
    run_id = report.get("runId") or paths.new_run_id()
    run_dir = paths.ensure_run_dir(run_id)
    path = os.path.join(run_dir, "report.json")
    report["reportPath"] = path.replace("\\", "/")
    with open(path, "w", encoding="utf-8") as f:
        json.dump(report, f, indent=2)
    return report["reportPath"]
