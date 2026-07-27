"""
PIE-safe async capture.

Unreal's take_high_res_screenshot is async and only advances while the editor
ticks. Blocking with time.sleep on the game thread prevents the shot from ever
finishing — so we request once, then poll across slate ticks.
"""

from __future__ import annotations

import glob
import os
import shutil
import time
from dataclasses import dataclass, field
from typing import Any, Callable

from . import paths
from . import probes
from . import report as report_mod

OnComplete = Callable[[dict[str, Any]], None]


@dataclass
class _Job:
    run_id: str
    width: int
    height: int
    camera_name: str
    dest_path: str
    relative_name: str
    started_at: float
    on_complete: OnComplete
    task: Any = None
    errors: list[str] = field(default_factory=list)
    tick_handle: Any = None
    frames_waited: int = 0


_job: _Job | None = None
_busy = False


def is_busy() -> bool:
    return _busy


def _active_camera(world):
    import unreal  # type: ignore

    try:
        pc = unreal.GameplayStatics.get_player_controller(world, 0)
        if pc is not None:
            vt = pc.get_view_target()
            if vt is not None:
                return vt
            pawn = pc.get_controlled_pawn()
            if pawn is not None:
                return pawn
    except Exception:
        pass
    try:
        cams = unreal.GameplayStatics.get_all_actors_of_class(world, unreal.CameraActor)
        if cams:
            return cams[0]
    except Exception:
        pass
    return None


def _resolve_camera(world, camera_name: str):
    import unreal  # type: ignore

    if camera_name:
        try:
            for a in unreal.GameplayStatics.get_all_actors_of_class(world, unreal.Actor) or []:
                if a and (a.get_actor_label() == camera_name or a.get_name() == camera_name):
                    return a
        except Exception:
            pass
    return _active_camera(world)


def _camera_label(camera) -> str:
    if camera is None:
        return ""
    try:
        return camera.get_actor_label() or camera.get_name()
    except Exception:
        return "camera"


def _screenshots_dirs() -> list[str]:
    root = os.path.join(paths.project_root(), "Saved", "Screenshots")
    return [
        root,
        os.path.join(root, "Windows"),
        os.path.join(root, "WindowsEditor"),
        os.path.join(root, "Linux"),
        os.path.join(root, "Mac"),
    ]


def _find_shot(relative_name: str, since: float) -> str | None:
    """Locate a newly written screenshot by name or newest mtime."""
    candidates: list[str] = []
    for d in _screenshots_dirs():
        if not os.path.isdir(d):
            continue
        direct = os.path.join(d, relative_name)
        if os.path.isfile(direct) and os.path.getsize(direct) > 0:
            if os.path.getmtime(direct) >= since - 1.0:
                return direct
        for pattern in ("**/*.png", "**/*.PNG"):
            for f in glob.glob(os.path.join(d, pattern), recursive=True):
                try:
                    if os.path.getmtime(f) >= since - 0.5 and os.path.getsize(f) > 0:
                        candidates.append(f)
                except OSError:
                    continue
        # also match by basename
        base = os.path.basename(relative_name)
        for f in glob.glob(os.path.join(d, "**", base), recursive=True):
            if os.path.isfile(f) and os.path.getsize(f) > 0:
                return f

    if candidates:
        candidates.sort(key=lambda p: os.path.getmtime(p), reverse=True)
        return candidates[0]
    return None


def _build_result(
    run_id: str,
    image_path: str,
    width: int,
    height: int,
    camera_label: str,
    actors: list,
    violations: list,
) -> dict[str, Any]:
    metrics = {
        "meanLuminance": -1.0,
        "magentaRatio": -1.0,
        "frameTimeMs": 0.0,
        "drawCalls": 0,
        "triangles": 0,
        "probeCount": len(actors),
        "visibleProbes": sum(1 for a in actors if a.get("visible")),
    }
    result = {
        "runId": run_id,
        "imagePath": image_path.replace("\\", "/") if image_path else "",
        "cameraName": camera_label,
        "width": width,
        "height": height,
        "actors": actors,
        "metrics": metrics,
        "violations": violations,
        "console": [],
    }
    try:
        from . import logs

        result["console"] = logs.snapshot("Warning")
    except Exception:
        pass
    report_mod.write_capture_sidecar(result)
    return result


def _finish(job: _Job, image_src: str | None, fail_message: str | None = None) -> None:
    global _job, _busy

    try:
        import unreal  # type: ignore

        if job.tick_handle is not None:
            unreal.unregister_slate_post_tick_callback(job.tick_handle)
    except Exception:
        pass

    world = probes.get_game_world()
    actors = probes.collect_actors(world)
    state_violations = probes.evaluate_state_heuristics(actors)
    camera_label = ""

    final_path = ""
    if image_src and os.path.isfile(image_src):
        try:
            os.makedirs(os.path.dirname(job.dest_path), exist_ok=True)
            if os.path.abspath(image_src) != os.path.abspath(job.dest_path):
                shutil.copy2(image_src, job.dest_path)
            else:
                # already at dest
                pass
            if os.path.isfile(job.dest_path) and os.path.getsize(job.dest_path) > 0:
                final_path = job.dest_path
        except Exception as ex:
            job.errors.append(f"copy: {ex}")
            if os.path.isfile(image_src):
                final_path = image_src

    violations = list(state_violations)
    if not final_path:
        msg = fail_message or ("Failed to write capture PNG. " + "; ".join(job.errors[:4]))
        violations.append(
            {
                "code": "capture_failed",
                "severity": "error",
                "message": msg or "Failed to write capture PNG.",
                "implicatedAssets": [],
            }
        )

    result = _build_result(
        job.run_id,
        final_path,
        job.width,
        job.height,
        camera_label,
        actors,
        violations,
    )
    cb = job.on_complete
    _job = None
    _busy = False
    cb(result)


def _poll(_dt: float) -> None:
    global _job
    job = _job
    if job is None:
        return

    job.frames_waited += 1
    elapsed = time.time() - job.started_at

    # Task done?
    try:
        if job.task is not None:
            done = False
            if hasattr(job.task, "is_task_done"):
                done = bool(job.task.is_task_done())
            elif hasattr(job.task, "is_valid") and hasattr(job.task, "is_completed"):
                done = bool(job.task.is_completed())
            if done:
                found = _find_shot(job.relative_name, job.started_at)
                if found:
                    _finish(job, found)
                    return
    except Exception as ex:
        job.errors.append(f"task_poll: {ex}")

    # File appeared?
    found = _find_shot(job.relative_name, job.started_at)
    if found:
        _finish(job, found)
        return

    # Dest already written somehow
    if os.path.isfile(job.dest_path) and os.path.getsize(job.dest_path) > 0:
        _finish(job, job.dest_path)
        return

    # Timeout (~8s)
    if elapsed > 8.0 or job.frames_waited > 480:
        _finish(
            job,
            None,
            "Timed out waiting for screenshot. "
            + ("; ".join(job.errors) if job.errors else "No file written under Saved/Screenshots."),
        )


def request_capture(
    on_complete: OnComplete,
    run_id: str | None = None,
    width: int = 1280,
    height: int = 720,
    camera_name: str = "",
) -> None:
    """Start an async capture; invokes on_complete later (never blocks the game thread)."""
    global _job, _busy
    import unreal  # type: ignore

    if _busy:
        on_complete(
            _build_result(
                run_id or paths.new_run_id(),
                "",
                width,
                height,
                "",
                [],
                [
                    {
                        "code": "capture_busy",
                        "severity": "error",
                        "message": "A capture is already in progress.",
                        "implicatedAssets": [],
                    }
                ],
            )
        )
        return

    if not run_id:
        run_id = paths.new_run_id()
    w = int(width) if width > 0 else 1280
    h = int(height) if height > 0 else 720

    world = probes.get_game_world()
    if world is None:
        on_complete(
            _build_result(
                run_id,
                "",
                0,
                0,
                "",
                [],
                [
                    {
                        "code": "no_world",
                        "severity": "error",
                        "message": "No game/editor world available for capture. Enter PIE first.",
                        "implicatedAssets": [],
                    }
                ],
            )
        )
        return

    run_dir = paths.ensure_run_dir(run_id)
    dest_path = os.path.join(run_dir, "capture.png")
    # Relative name WITHOUT spaces — Unreal writes under Saved/Screenshots/...
    relative_name = f"AIHarness_{run_id}.png"

    camera = _resolve_camera(world, camera_name)
    job = _Job(
        run_id=run_id,
        width=w,
        height=h,
        camera_name=camera_name,
        dest_path=dest_path,
        relative_name=relative_name,
        started_at=time.time(),
        on_complete=on_complete,
    )

    # Request screenshot (async). Prefer relative filename to avoid OneDrive space issues.
    try:
        if camera is not None:
            job.task = unreal.AutomationLibrary.take_high_res_screenshot(
                w, h, relative_name, camera
            )
        else:
            job.task = unreal.AutomationLibrary.take_high_res_screenshot(w, h, relative_name)
    except TypeError:
        try:
            job.task = unreal.AutomationLibrary.take_high_res_screenshot(w, h, relative_name)
        except Exception as ex:
            job.errors.append(f"take_high_res_screenshot: {ex}")
    except Exception as ex:
        job.errors.append(f"take_high_res_screenshot: {ex}")

    # Also kick console HighResShot as a second path (still async)
    try:
        cmd = f"HighResShot {w}x{h}"
        try:
            unreal.SystemLibrary.execute_console_command(world, cmd)
        except Exception:
            unreal.SystemLibrary.execute_console_command(None, cmd)
    except Exception as ex:
        job.errors.append(f"HighResShot: {ex}")

    _busy = True
    _job = job
    job.tick_handle = unreal.register_slate_post_tick_callback(_poll)


def capture_now(
    run_id: str | None = None,
    width: int = 1280,
    height: int = 720,
    camera_name: str = "",
) -> dict[str, Any]:
    """
    Sync wrapper kept for menu 'Capture Now'.
    WARNING: must not be called from the slate tick that also needs to pump screenshots.
    For bridge/MCP/scenario use request_capture instead.
    """
    box: dict[str, Any] = {}

    def _done(result: dict[str, Any]) -> None:
        box["result"] = result

    request_capture(_done, run_id=run_id, width=width, height=height, camera_name=camera_name)

    # Spin by letting Unreal process ticks via slate — we cannot sleep usefully.
    # For menu use, poll the file with short yields using unreal's tick isn't available
    # synchronously; wait on the job flag with tiny sleeps ONLY if we're not on game thread.
    # Menu button runs on game thread too — so just wait a few pump iterations via
    # EditorTask isn't possible. Return a pending-style failure instructing async use,
    # OR poll file for up to 2s with sleep as best-effort for menu only.
    deadline = time.time() + 6.0
    while "result" not in box and time.time() < deadline:
        time.sleep(0.05)
    if "result" in box:
        return box["result"]
    return _build_result(
        run_id or paths.new_run_id(),
        "",
        width,
        height,
        "",
        probes.collect_actors(),
        [
            {
                "code": "capture_timeout",
                "severity": "error",
                "message": "capture_now timed out (use async request_capture from MCP).",
                "implicatedAssets": [],
            }
        ],
    )
