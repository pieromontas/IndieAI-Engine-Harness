"""Main-thread method dispatch for bridge requests."""

from __future__ import annotations

import importlib
import json
import os
import shutil
from typing import Any, Callable

from . import capture as capture_mod
from . import logs
from . import paths
from . import probes
from . import scenario as scenario_mod


def _parse_params(params_json: str) -> dict[str, Any]:
    if not params_json:
        return {}
    try:
        data = json.loads(params_json)
        return data if isinstance(data, dict) else {}
    except Exception:
        return {}


def _ok(req_id: str, result: Any) -> dict[str, Any]:
    return {
        "id": req_id,
        "ok": True,
        "error": "",
        "resultJson": json.dumps(result if result is not None else {}),
    }


def _err(req_id: str, message: str) -> dict[str, Any]:
    return {
        "id": req_id,
        "ok": False,
        "error": message,
        "resultJson": "{}",
    }


def status() -> dict[str, Any]:
    import unreal  # type: ignore

    pie = False
    scene = ""
    version = ""
    try:
        version = unreal.SystemLibrary.get_engine_version()
    except Exception:
        version = "unknown"
    try:
        ues = unreal.get_editor_subsystem(unreal.UnrealEditorSubsystem)
        gw = ues.get_game_world()
        pie = gw is not None
        world = gw or ues.get_editor_world()
        if world is not None:
            scene = str(world.get_name())
    except Exception:
        pass

    from . import bridge

    return {
        "connected": bridge.is_listening(),
        "engine": "unreal",
        "unityVersion": version,  # keep field name for schema parity; also expose engineVersion
        "engineVersion": version,
        "isPlaying": pie,
        "isPaused": False,
        "isCompiling": False,
        "currentScene": scene,
        "port": bridge.get_port(),
        "clientCount": bridge.client_count(),
        "lastRunId": bridge.get_last_run_id(),
    }


def dispatch(
    request: dict[str, Any],
    complete_deferred: Callable[[dict[str, Any]], None] | None = None,
) -> dict[str, Any] | None:
    """Return a response dict, or None if deferred (async completion)."""
    req_id = request.get("id") or ""
    method = (request.get("method") or "").strip()
    params = _parse_params(request.get("paramsJson") or "")

    try:
        if method == "status":
            return _ok(req_id, status())

        if method in ("log", "console_log"):
            sev = params.get("severity") or "Warning"
            since = float(params.get("since") or 0)
            return _ok(req_id, {"entries": logs.snapshot(sev, since)})

        if method == "console":
            # Ambiguous with Unity's console-read; support both:
            # - { command: "stat fps" } => execute
            # - { severity: "Warning" } without command => read log
            cmd = params.get("command") or params.get("cmd") or ""
            if cmd:
                import unreal  # type: ignore

                try:
                    unreal.SystemLibrary.execute_console_command(None, str(cmd))
                    queued = True
                except Exception as ex:
                    return _err(req_id, f"Console command failed: {ex}")
                return _ok(req_id, {"queued": queued, "command": cmd})
            sev = params.get("severity") or "Warning"
            since = float(params.get("since") or 0)
            return _ok(req_id, {"entries": logs.snapshot(sev, since)})

        if method == "refresh":
            errors: list[str] = []
            reloaded: list[str] = []
            for mod_name in (
                "harness.paths",
                "harness.logs",
                "harness.probes",
                "harness.capture",
                "harness.scenario",
                "harness.report",
                "harness.handlers",
                "harness.window",
            ):
                try:
                    mod = importlib.import_module(mod_name)
                    importlib.reload(mod)
                    reloaded.append(mod_name)
                except Exception as ex:
                    errors.append(f"{mod_name}: {ex}")

            live_coding = bool(params.get("liveCoding") or params.get("live_coding"))
            if live_coding:
                try:
                    import unreal  # type: ignore

                    unreal.SystemLibrary.execute_console_command(None, "LiveCoding.Compile")
                except Exception as ex:
                    errors.append(f"LiveCoding.Compile: {ex}")

            return _ok(
                req_id,
                {
                    "compiled": True,
                    "hasErrors": len(errors) > 0,
                    "errors": errors,
                    "reloaded": reloaded,
                    "waitSeconds": 0.0,
                },
            )

        if method == "capture":
            if complete_deferred is None:
                return _err(req_id, "capture requires deferred completion")

            def _done(result: dict[str, Any]) -> None:
                from . import bridge

                bridge.set_last_run_id(result.get("runId") or "")
                complete_deferred(_ok(req_id, result))

            capture_mod.request_capture(
                _done,
                run_id=params.get("runId") or None,
                width=int(params.get("width") or 1280),
                height=int(params.get("height") or 720),
                camera_name=str(params.get("camera") or ""),
            )
            return None  # deferred

        if method == "scene_dump":
            return _ok(req_id, probes.dump_scene())

        if method == "list_scenarios":
            return _ok(req_id, {"scenarios": scenario_mod.list_scenarios()})

        if method == "run_scenario":
            if complete_deferred is None:
                return _err(req_id, "run_scenario requires deferred completion")
            sid = str(params.get("scenario") or "")
            seed = int(params.get("seed") or 42)
            if not sid:
                return _err(req_id, "Missing scenario id")

            def _done(report: dict[str, Any]) -> None:
                from . import bridge

                bridge.set_last_run_id(report.get("runId") or "")
                complete_deferred(_ok(req_id, report))

            scenario_mod.begin(sid, seed, _done)
            return None  # deferred

        if method == "input":
            # Map to console command for Unreal
            action = str(params.get("action") or "")
            cmd = str(params.get("command") or action)
            if not cmd:
                return _err(req_id, "Missing action/command")
            import unreal  # type: ignore

            unreal.SystemLibrary.execute_console_command(None, cmd)
            return _ok(
                req_id,
                {
                    "queued": True,
                    "action": action,
                    "duration": float(params.get("duration") or 0.2),
                },
            )

        if method == "compare_baseline":
            baseline_name = str(params.get("baseline") or "default")
            candidate = str(params.get("candidate") or "")
            save = str(params.get("save") or "false").lower() in ("1", "true", "yes")
            threshold = float(params.get("ssimThreshold") or 0.95)
            base_dir = paths.ensure_baselines_dir()
            baseline_path = os.path.join(base_dir, f"{baseline_name}.png").replace("\\", "/")
            if save and candidate and os.path.isfile(candidate):
                shutil.copy2(candidate, baseline_path)
            return _ok(
                req_id,
                {
                    "baselinePath": baseline_path,
                    "candidatePath": candidate,
                    "ssim": -1.0,
                    "phashDistance": -1.0,
                    "passed": False,
                    "ssimThreshold": threshold,
                    "diffImagePath": "",
                },
            )

        return _err(req_id, f"Unknown method '{method}'")
    except Exception as ex:
        return _err(req_id, str(ex))
