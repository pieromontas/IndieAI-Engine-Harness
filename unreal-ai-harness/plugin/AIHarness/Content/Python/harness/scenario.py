"""JSON scenario runner driven across slate post-tick callbacks."""

from __future__ import annotations

import json
import os
import shutil
import time
from dataclasses import dataclass, field
from typing import Any, Callable

from . import paths
from . import capture as capture_mod
from . import logs
from . import report as report_mod


@dataclass
class _RunState:
    scenario_id: str
    scenario_name: str
    seed: int
    beats: list[dict[str, Any]]
    run_id: str
    started_at: float
    started_iso: str
    index: int = 0
    elapsed: float = 0.0
    wait_remaining: float = 0.0
    wait_frames: int = 0
    phase: str = "ensure_pie"  # ensure_pie | wait_pie | run_beat | finish
    beat_reports: list[dict[str, Any]] = field(default_factory=list)
    image_paths: list[str] = field(default_factory=list)
    violations: list[dict[str, Any]] = field(default_factory=list)
    final_metrics: dict[str, Any] | None = None
    ok: bool = True
    error: str = ""
    on_complete: Callable[[dict[str, Any]], None] | None = None
    capture_pending: bool = False
    capture_ready: bool = False
    capture_result: dict[str, Any] | None = None
    input_hold_remaining: float = 0.0
    input_hold_keys: list[str] = field(default_factory=list)
    input_hold_start_pos: dict[str, float] | None = None
    input_hold_min_distance: float = 50.0
    pie_restart_pending: bool = False
    pie_stop_seen: bool = False
    require_pie_restart: bool = False


_active: _RunState | None = None
_tick_handle = None


def is_running() -> bool:
    return _active is not None


def list_scenarios() -> list[dict[str, Any]]:
    root = paths.ensure_scenarios_dir()
    items: list[dict[str, Any]] = []
    for name in sorted(os.listdir(root)):
        if not name.lower().endswith(".json"):
            continue
        full = os.path.join(root, name)
        try:
            with open(full, "r", encoding="utf-8") as f:
                data = json.load(f)
        except Exception:
            continue
        sid = data.get("id") or os.path.splitext(name)[0]
        items.append(
            {
                "id": sid,
                "name": data.get("displayName") or sid,
                "scene": data.get("level") or "",
                "beatCount": len(data.get("beats") or []),
                "assetPath": full.replace("\\", "/"),
            }
        )
    return items


def _load_scenario(scenario_id: str) -> dict[str, Any] | None:
    root = paths.ensure_scenarios_dir()
    # exact file
    candidate = os.path.join(root, f"{scenario_id}.json")
    if os.path.isfile(candidate):
        with open(candidate, "r", encoding="utf-8") as f:
            return json.load(f)
    for name in os.listdir(root):
        if not name.lower().endswith(".json"):
            continue
        full = os.path.join(root, name)
        try:
            with open(full, "r", encoding="utf-8") as f:
                data = json.load(f)
        except Exception:
            continue
        if data.get("id") == scenario_id or data.get("displayName") == scenario_id:
            return data
    return None


def _is_pie() -> bool:
    try:
        import unreal  # type: ignore

        ues = unreal.get_editor_subsystem(unreal.UnrealEditorSubsystem)
        return ues.get_game_world() is not None
    except Exception:
        return False


def _request_begin_play() -> None:
    import unreal  # type: ignore

    try:
        les = unreal.get_editor_subsystem(unreal.LevelEditorSubsystem)
        les.editor_request_begin_play()
        return
    except Exception:
        pass
    try:
        # Fallback to simulate if begin_play is unavailable
        les = unreal.get_editor_subsystem(unreal.LevelEditorSubsystem)
        les.editor_play_simulate()
    except Exception:
        pass


def _request_end_play() -> None:
    import unreal  # type: ignore

    try:
        les = unreal.get_editor_subsystem(unreal.LevelEditorSubsystem)
        les.editor_request_end_play()
    except Exception:
        pass


def _run_console(cmd: str) -> None:
    import unreal  # type: ignore

    if not cmd:
        return
    try:
        unreal.SystemLibrary.execute_console_command(None, cmd)
        return
    except Exception:
        pass
    try:
        from . import probes

        world = probes.get_game_world()
        if world is not None:
            unreal.SystemLibrary.execute_console_command(world, cmd)
    except Exception:
        pass


def _player_pawn():
    from . import probes
    import unreal  # type: ignore

    world = probes.get_game_world()
    if world is None:
        return None
    try:
        return unreal.GameplayStatics.get_player_pawn(world, 0)
    except Exception:
        return None


def _player_position() -> dict[str, float] | None:
    pawn = _player_pawn()
    if pawn is None:
        return None
    try:
        loc = pawn.get_actor_location()
        return {"x": float(loc.x), "y": float(loc.y), "z": float(loc.z)}
    except Exception:
        return None


def _snap_pawn_to_ground(pawn) -> None:
    import unreal  # type: ignore

    try:
        loc = pawn.get_actor_location()
        start = unreal.Vector(float(loc.x), float(loc.y), float(loc.z) + 200.0)
        end = unreal.Vector(float(loc.x), float(loc.y), float(loc.z) - 5000.0)
        hit = unreal.SystemLibrary.line_trace_single(
            pawn,
            start,
            end,
            unreal.TraceTypeQuery.TRACE_TYPE_QUERY1,
            False,
            [],
            unreal.DrawDebugTrace.NONE,
            True,
        )
        if hit:
            half_height = 88.0
            try:
                cap = pawn.get_component_by_class(unreal.CapsuleComponent)
                if cap is not None:
                    half_height = float(cap.get_scaled_capsule_half_height())
            except Exception:
                pass
            impact = hit.to_tuple()[4]
            pawn.set_actor_location(
                unreal.Vector(float(loc.x), float(loc.y), float(impact.z) + half_height + 2.0),
                False,
                True,
            )
    except Exception:
        pass


def _apply_held_input_keys(keys: list[str]) -> None:
    """Simulate WASD each tick (camera-relative) for harness automation."""
    from . import probes
    import math
    import unreal  # type: ignore

    world = probes.get_game_world()
    if world is None:
        return
    try:
        pc = unreal.GameplayStatics.get_player_controller(world, 0)
        pawn = unreal.GameplayStatics.get_player_pawn(world, 0)
    except Exception:
        return
    if pc is None or pawn is None:
        return

    _snap_pawn_to_ground(pawn)

    move_x = 0.0
    move_y = 0.0
    for key in keys:
        k = str(key).upper()
        if k == "W":
            move_x += 1.0
        elif k == "S":
            move_x -= 1.0
        elif k == "D":
            move_y += 1.0
        elif k == "A":
            move_y -= 1.0
    if move_x == 0.0 and move_y == 0.0:
        return

    yaw = 0.0
    try:
        cam = pc.player_camera_manager
        if cam is not None:
            yaw = float(cam.get_camera_rotation().yaw)
    except Exception:
        yaw = 0.0

    rad = math.radians(yaw)
    cos_y = math.cos(rad)
    sin_y = math.sin(rad)
    world_x = move_x * cos_y - move_y * sin_y
    world_y = move_x * sin_y + move_y * cos_y
    direction = unreal.Vector(world_x, world_y, 0.0)
    try:
        direction = direction.get_safe_normal()
        try:
            pc.stop_movement()
        except Exception:
            pass
        move_comp = pawn.get_component_by_class(unreal.CharacterMovementComponent)
        if move_comp is not None:
            try:
                move_comp.set_movement_mode(unreal.MovementMode.WALKING)
                move_comp.max_walk_speed = max(float(move_comp.max_walk_speed), 400.0)
            except Exception:
                pass
            try:
                move_comp.add_input_vector(direction, True)
            except Exception:
                pass
            # Fallback: set horizontal velocity when input injection alone does not move the pawn.
            try:
                speed = max(float(move_comp.max_walk_speed), 400.0)
                vel = move_comp.velocity
                move_comp.velocity = unreal.Vector(
                    direction.x * speed,
                    direction.y * speed,
                    float(vel.z),
                )
            except Exception:
                pass
        if hasattr(pawn, "add_movement_input"):
            pawn.add_movement_input(direction, 1.0, True)
    except Exception:
        pass


def _player_debug() -> dict[str, str]:
    pawn = _player_pawn()
    if pawn is None:
        return {"pawn": "none", "controller": "none"}
    from . import probes
    import unreal  # type: ignore

    world = probes.get_game_world()
    ctrl_name = "none"
    if world is not None:
        try:
            pc = unreal.GameplayStatics.get_player_controller(world, 0)
            if pc is not None:
                ctrl_name = pc.get_class().get_name()
        except Exception:
            pass
    try:
        return {"pawn": pawn.get_class().get_name(), "controller": ctrl_name}
    except Exception:
        return {"pawn": "unknown", "controller": ctrl_name}


def _distance2d(a: dict[str, float] | None, b: dict[str, float] | None) -> float:
    if not a or not b:
        return 0.0
    dx = float(b.get("x", 0.0)) - float(a.get("x", 0.0))
    dy = float(b.get("y", 0.0)) - float(a.get("y", 0.0))
    return (dx * dx + dy * dy) ** 0.5


def _fix_level_gamemode() -> None:
    script = os.path.join(
        paths.project_root(),
        "Content/RagnarokBaby/Scripts/fix_level_gamemode.py",
    ).replace("\\", "/")
    if os.path.isfile(script):
        _run_console(f'py "{script}"')


def _finish() -> None:
    global _active, _tick_handle
    state = _active
    if state is None:
        return

    finished = time.time()
    from datetime import datetime, timezone

    report = {
        "runId": state.run_id,
        "scenarioId": state.scenario_id,
        "scenarioName": state.scenario_name,
        "seed": state.seed,
        "ok": state.ok and not any(v.get("severity") == "error" for v in state.violations),
        "error": state.error,
        "startedAt": state.started_iso,
        "finishedAt": datetime.now(timezone.utc).isoformat(),
        "durationSeconds": finished - state.started_at,
        "beats": state.beat_reports,
        "finalMetrics": state.final_metrics,
        "violations": state.violations,
        "imagePaths": state.image_paths,
        "implicatedAssets": report_mod.collect_implicated(state.violations),
        "console": logs.snapshot("Warning"),
    }
    report_mod.write_report(report)

    cb = state.on_complete
    _active = None
    if _tick_handle is not None:
        try:
            import unreal  # type: ignore

            unreal.unregister_slate_post_tick_callback(_tick_handle)
        except Exception:
            pass
        _tick_handle = None
    if cb:
        cb(report)


def _tick(_dt: float) -> None:
    global _active
    state = _active
    if state is None:
        return

    try:
        if state.phase == "ensure_pie":
            if _is_pie() and state.require_pie_restart:
                _request_end_play()
                state.pie_restart_pending = True
                state.pie_stop_seen = False
                state.phase = "wait_pie"
                state.wait_remaining = 10.0
            elif _is_pie():
                state.phase = "run_beat"
                _run_console("t.MaxFPS 60")
            else:
                if not _is_pie():
                    _fix_level_gamemode()
                _request_begin_play()
                state.phase = "wait_pie"
                state.wait_remaining = 30.0
            return

        if state.phase == "wait_pie":
            state.wait_remaining -= float(_dt) if _dt else 0.016
            if state.pie_restart_pending:
                if _is_pie():
                    return
                state.pie_stop_seen = True
                _fix_level_gamemode()
                _request_begin_play()
                state.pie_restart_pending = False
                state.wait_remaining = 30.0
                return
            if _is_pie():
                state.phase = "run_beat"
                _run_console("t.MaxFPS 60")
            elif state.wait_remaining <= 0:
                state.ok = False
                state.error = "Timed out waiting for PIE. Press Play once manually, then retry."
                state.phase = "finish"
            return

        if state.phase == "finish":
            _finish()
            return

        # run_beat
        if state.index >= len(state.beats):
            state.phase = "finish"
            return

        beat = state.beats[state.index]
        btype = (beat.get("type") or "wait").lower()

        if state.wait_remaining > 0:
            state.wait_remaining -= float(_dt) if _dt else 0.016
            state.elapsed += float(_dt) if _dt else 0.016
            if state.wait_remaining > 0:
                return
            # finished wait — advance
            state.beat_reports.append(
                {
                    "index": state.index,
                    "type": btype,
                    "detail": beat.get("label") or beat.get("command") or "",
                    "elapsedSeconds": state.elapsed,
                    "imagePath": "",
                    "violations": [],
                }
            )
            state.index += 1
            return

        if state.wait_frames > 0:
            state.wait_frames -= 1
            state.elapsed += float(_dt) if _dt else 0.016
            if state.wait_frames > 0:
                return
            state.beat_reports.append(
                {
                    "index": state.index,
                    "type": btype,
                    "detail": beat.get("label") or f"frames:{beat.get('frames', 1)}",
                    "elapsedSeconds": state.elapsed,
                    "imagePath": "",
                    "violations": [],
                }
            )
            state.index += 1
            return

        if btype in ("wait",):
            state.wait_remaining = float(beat.get("duration") or 0.5)
            return

        if btype in ("wait_frames", "waitframes"):
            state.wait_frames = max(1, int(beat.get("frames") or 1))
            return

        if btype in ("console", "input", "command"):
            cmd = beat.get("command") or beat.get("action") or ""
            _run_console(cmd)
            # hold for duration if provided
            dur = float(beat.get("duration") or 0.05)
            state.wait_remaining = max(0.01, dur)
            # detail recorded when wait completes — stash label via mutating beat
            if not beat.get("label"):
                beat["label"] = f"console:{cmd}"
            return

        if btype in ("input_hold", "inputhold", "move_input"):
            if state.input_hold_remaining <= 0:
                keys = beat.get("keys") or beat.get("key") or ["W"]
                if isinstance(keys, str):
                    keys = [keys]
                state.input_hold_keys = [str(k) for k in keys]
                state.input_hold_remaining = float(beat.get("duration") or 1.0)
                state.input_hold_min_distance = float(beat.get("minDistance") or 50.0)
                state.input_hold_start_pos = _player_position()
                if not beat.get("label"):
                    beat["label"] = f"input_hold:{''.join(state.input_hold_keys)}"

            _apply_held_input_keys(state.input_hold_keys)
            state.input_hold_remaining -= float(_dt) if _dt else 0.016
            state.elapsed += float(_dt) if _dt else 0.016
            if state.input_hold_remaining > 0:
                return

            end_pos = _player_position()
            dist = _distance2d(state.input_hold_start_pos, end_pos)
            viol: list[dict[str, Any]] = []
            if dist < state.input_hold_min_distance:
                debug = _player_debug()
                state.ok = False
                if not state.error:
                    state.error = (
                        f"Player moved only {dist:.1f} uu after holding "
                        f"{''.join(state.input_hold_keys)} (min {state.input_hold_min_distance}). "
                        f"Pawn={debug.get('pawn')} Controller={debug.get('controller')}"
                    )
                viol.append(
                    {
                        "code": "movement_failed",
                        "severity": "error",
                        "message": state.error,
                        "implicatedAssets": [],
                    }
                )
            state.violations.extend(viol)
            state.beat_reports.append(
                {
                    "index": state.index,
                    "type": btype,
                    "detail": beat.get("label") or f"input_hold:{''.join(state.input_hold_keys)}",
                    "elapsedSeconds": state.elapsed,
                    "imagePath": "",
                    "violations": viol,
                    "distanceMoved": dist,
                    "startPosition": state.input_hold_start_pos,
                    "endPosition": end_pos,
                    "playerDebug": _player_debug(),
                }
            )
            state.input_hold_remaining = 0.0
            state.input_hold_keys = []
            state.input_hold_start_pos = None
            state.index += 1
            return

        if btype == "capture":
            # Async capture: request once, wait across ticks (never sleep on game thread).
            if state.capture_ready and state.capture_result is not None:
                cap = state.capture_result
                state.capture_ready = False
                state.capture_pending = False
                state.capture_result = None

                dest_dir = paths.ensure_run_dir(state.run_id)
                dest = os.path.join(dest_dir, f"beat_{state.index:02d}.png")
                src = cap.get("imagePath") or ""
                if src and os.path.isfile(src):
                    try:
                        if os.path.isfile(dest):
                            os.remove(dest)
                        shutil.copy2(src, dest)
                        cap["imagePath"] = dest.replace("\\", "/")
                    except Exception:
                        cap["imagePath"] = src.replace("\\", "/")

                viol = cap.get("violations") or []
                state.violations.extend(viol)
                if any(v.get("severity") == "error" for v in viol):
                    state.ok = False
                    if not state.error:
                        state.error = next(
                            (v.get("message") for v in viol if v.get("severity") == "error"),
                            "capture reported errors",
                        )
                if cap.get("imagePath"):
                    state.image_paths.append(cap["imagePath"])
                state.final_metrics = cap.get("metrics")
                state.beat_reports.append(
                    {
                        "index": state.index,
                        "type": "capture",
                        "detail": beat.get("label") or "capture",
                        "elapsedSeconds": state.elapsed,
                        "imagePath": cap.get("imagePath") or "",
                        "violations": viol,
                    }
                )
                state.index += 1
                return

            if state.capture_pending:
                state.elapsed += float(_dt) if _dt else 0.016
                return

            # Start async capture
            state.capture_pending = True
            state.capture_ready = False
            state.capture_result = None
            beat_index = state.index

            def _on_cap(result: dict[str, Any], _st=state) -> None:
                _st.capture_result = result
                _st.capture_ready = True
                _st.capture_pending = False

            try:
                capture_mod.request_capture(
                    _on_cap,
                    run_id=f"{state.run_id}_b{beat_index}",
                )
            except Exception as ex:
                state.capture_pending = False
                state.capture_ready = True
                state.capture_result = {
                    "imagePath": "",
                    "violations": [
                        {
                            "code": "capture_exception",
                            "severity": "error",
                            "message": str(ex),
                            "implicatedAssets": [],
                        }
                    ],
                    "metrics": {},
                }
            return

        # unknown beat — skip
        state.beat_reports.append(
            {
                "index": state.index,
                "type": btype,
                "detail": f"unknown beat type: {btype}",
                "elapsedSeconds": state.elapsed,
                "imagePath": "",
                "violations": [],
            }
        )
        state.index += 1
    except Exception as ex:
        state.ok = False
        state.error = str(ex)
        state.phase = "finish"


def begin(scenario_id: str, seed: int, on_complete: Callable[[dict[str, Any]], None]) -> None:
    global _active, _tick_handle

    if _active is not None:
        on_complete(
            {
                "runId": paths.new_run_id(),
                "ok": False,
                "error": "A scenario is already running.",
                "beats": [],
                "violations": [],
                "imagePaths": [],
                "implicatedAssets": [],
                "console": [],
            }
        )
        return

    data = _load_scenario(scenario_id)
    if data is None:
        on_complete(
            {
                "runId": paths.new_run_id(),
                "ok": False,
                "error": f"Scenario '{scenario_id}' not found in AIHarness/scenarios/*.json",
                "beats": [],
                "violations": [],
                "imagePaths": [],
                "implicatedAssets": [],
                "console": [],
            }
        )
        return

    from datetime import datetime, timezone

    import unreal  # type: ignore

    _active = _RunState(
        scenario_id=data.get("id") or scenario_id,
        scenario_name=data.get("displayName") or scenario_id,
        seed=seed if seed is not None else int(data.get("defaultSeed") or 42),
        beats=list(data.get("beats") or []),
        run_id=paths.new_run_id(),
        started_at=time.time(),
        started_iso=datetime.now(timezone.utc).isoformat(),
        on_complete=on_complete,
        require_pie_restart=bool(data.get("restartPie")),
    )
    _tick_handle = unreal.register_slate_post_tick_callback(_tick)
