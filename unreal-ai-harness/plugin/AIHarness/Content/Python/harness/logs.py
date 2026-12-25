"""Tail Unreal Editor log files into ConsoleEntry-shaped dicts."""

from __future__ import annotations

import os
import re
import time
from typing import Any

from . import paths

_LINE_RE = re.compile(
    r"^(?P<ts>(?:\[[^\]]*\])*)\s*(?P<cat>[A-Za-z0-9_.]+):\s*(?P<sev>Error|Warning|Display|Log|Verbose|Fatal|VeryVerbose):\s*(?P<msg>.*)$"
)

_SEVERITY_RANK = {
    "log": 0,
    "display": 0,
    "verbose": 0,
    "veryverbose": 0,
    "warning": 1,
    "error": 2,
    "fatal": 3,
    "exception": 3,
}


def _find_log_file() -> str | None:
    root = paths.project_root()
    logs_dir = os.path.join(root, "Saved", "Logs")
    if not os.path.isdir(logs_dir):
        return None

    # Prefer <ProjectName>.log, else newest .log
    project_name = os.path.basename(os.path.normpath(root))
    preferred = os.path.join(logs_dir, f"{project_name}.log")
    if os.path.isfile(preferred):
        return preferred

    newest = None
    newest_mtime = -1.0
    for name in os.listdir(logs_dir):
        if not name.lower().endswith(".log"):
            continue
        full = os.path.join(logs_dir, name)
        try:
            mtime = os.path.getmtime(full)
        except OSError:
            continue
        if mtime > newest_mtime:
            newest_mtime = mtime
            newest = full
    return newest


def _rank(sev: str) -> int:
    return _SEVERITY_RANK.get((sev or "").lower(), 0)


def snapshot(min_severity: str = "Warning", since: float = 0.0, limit: int = 200) -> list[dict[str, Any]]:
    path = _find_log_file()
    if not path:
        return []

    try:
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            lines = f.readlines()[-2000:]
    except OSError:
        return []

    min_rank = _rank(min_severity)
    now = time.time()
    entries: list[dict[str, Any]] = []

    for line in lines:
        line = line.rstrip("\n")
        m = _LINE_RE.match(line)
        if m:
            sev = m.group("sev")
            msg = m.group("msg")
            cat = m.group("cat")
        else:
            # Fallback: keyword scan
            lower = line.lower()
            if "error:" in lower:
                sev, msg, cat = "Error", line, "Log"
            elif "warning:" in lower:
                sev, msg, cat = "Warning", line, "Log"
            else:
                continue

        if _rank(sev) < min_rank:
            continue

        # File mtime approximation when we can't parse timestamps
        ts = now
        if since and ts < since:
            continue

        entries.append(
            {
                "type": sev,
                "message": f"{cat}: {msg}" if cat else msg,
                "stackTrace": "",
                "timestamp": ts,
            }
        )

    return entries[-limit:]
