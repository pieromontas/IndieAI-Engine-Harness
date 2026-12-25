"""Project-relative paths for AIHarness artifacts."""

from __future__ import annotations

import os
import uuid
from datetime import datetime, timezone


def project_root() -> str:
    try:
        import unreal  # type: ignore

        # project_dir() can be relative to the editor; the MCP server runs somewhere else.
        return os.path.abspath(unreal.Paths.project_dir())
    except Exception:
        return os.path.abspath(os.getcwd())


def harness_root() -> str:
    return os.path.join(project_root(), "AIHarness")


def runs_root() -> str:
    return os.path.join(harness_root(), "runs")


def baselines_root() -> str:
    return os.path.join(harness_root(), "baselines")


def scenarios_root() -> str:
    return os.path.join(harness_root(), "scenarios")


def new_run_id() -> str:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
    return f"{stamp}-{uuid.uuid4().hex[:6]}"


def ensure_run_dir(run_id: str) -> str:
    path = os.path.join(runs_root(), run_id)
    os.makedirs(path, exist_ok=True)
    return path


def ensure_baselines_dir() -> str:
    path = baselines_root()
    os.makedirs(path, exist_ok=True)
    return path


def ensure_scenarios_dir() -> str:
    path = scenarios_root()
    os.makedirs(path, exist_ok=True)
    return path
