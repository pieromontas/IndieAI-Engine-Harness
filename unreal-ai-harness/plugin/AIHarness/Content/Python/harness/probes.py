"""Probe discovery via actor tags (no C++ component required)."""

from __future__ import annotations

import math
from typing import Any

from . import PROBE_TAG


def _safe_float(v: float) -> float:
    try:
        f = float(v)
        if math.isnan(f) or math.isinf(f):
            return 0.0
        return f
    except Exception:
        return 0.0


def _has_nan(x: float, y: float, z: float) -> bool:
    return any(math.isnan(v) or math.isinf(v) for v in (x, y, z))


def get_game_world():
    import unreal  # type: ignore

    try:
        ues = unreal.get_editor_subsystem(unreal.UnrealEditorSubsystem)
        world = ues.get_game_world()
        if world:
            return world
    except Exception:
        pass
    try:
        ues = unreal.get_editor_subsystem(unreal.UnrealEditorSubsystem)
        return ues.get_editor_world()
    except Exception:
        return None


def _player_controller(world):
    import unreal  # type: ignore

    try:
        return unreal.GameplayStatics.get_player_controller(world, 0)
    except Exception:
        return None


def collect_actors(world=None) -> list[dict[str, Any]]:
    import unreal  # type: ignore

    if world is None:
        world = get_game_world()
    if world is None:
        return []

    try:
        tagged = unreal.GameplayStatics.get_all_actors_with_tag(world, PROBE_TAG)
    except Exception:
        tagged = []

    pc = _player_controller(world)
    actors: list[dict[str, Any]] = []

    for actor in tagged or []:
        if actor is None:
            continue
        try:
            loc = actor.get_actor_location()
            rot = actor.get_actor_rotation()
            origin, extent = actor.get_actor_bounds(False)
            ox, oy, oz = float(origin.x), float(origin.y), float(origin.z)
            ex, ey, ez = float(extent.x), float(extent.y), float(extent.z)
            px, py, pz = float(loc.x), float(loc.y), float(loc.z)

            screen = {"x": 0.0, "y": 0.0, "width": 0.0, "height": 0.0}
            visible = False
            if pc is not None:
                # Project center + extent corners for a rough screen rect
                xs: list[float] = []
                ys: list[float] = []
                corners = [
                    (ox + sx * ex, oy + sy * ey, oz + sz * ez)
                    for sx in (-1, 1)
                    for sy in (-1, 1)
                    for sz in (-1, 1)
                ]
                for cx, cy, cz in corners:
                    ok, screen_pos = unreal.GameplayStatics.project_world_to_screen(
                        pc, unreal.Vector(cx, cy, cz)
                    )
                    if ok:
                        xs.append(float(screen_pos.x))
                        ys.append(float(screen_pos.y))
                if xs and ys:
                    min_x, max_x = min(xs), max(xs)
                    min_y, max_y = min(ys), max(ys)
                    screen = {
                        "x": min_x,
                        "y": min_y,
                        "width": max_x - min_x,
                        "height": max_y - min_y,
                    }
                    visible = True

            tags = []
            try:
                tags = [str(t) for t in actor.tags]
            except Exception:
                tags = [PROBE_TAG]

            anim_state = ""
            anim_time = 0.0
            try:
                mesh = actor.get_component_by_class(unreal.SkeletalMeshComponent)
                if mesh is not None:
                    anim = mesh.get_anim_instance()
                    if anim is not None:
                        anim_state = str(anim.get_class().get_name())
            except Exception:
                pass

            actors.append(
                {
                    "name": actor.get_actor_label() or actor.get_name(),
                    "path": actor.get_path_name(),
                    "position": {"x": _safe_float(px), "y": _safe_float(py), "z": _safe_float(pz)},
                    "rotationEuler": {
                        "x": _safe_float(rot.roll),
                        "y": _safe_float(rot.pitch),
                        "z": _safe_float(rot.yaw),
                    },
                    "screenRect": screen,
                    "animState": anim_state,
                    "animNormalizedTime": anim_time,
                    "visible": visible,
                    "hasNaN": _has_nan(px, py, pz),
                    "tags": tags,
                    "boundsHeight": abs(ez) * 2.0,
                    "floorY": -500.0,
                    "critical": True,
                }
            )
        except Exception:
            continue

    return actors


def dump_scene() -> dict[str, Any]:
    import unreal  # type: ignore

    world = get_game_world()
    scene_name = ""
    root_names: list[str] = []
    if world is not None:
        try:
            scene_name = str(world.get_name())
        except Exception:
            scene_name = ""
        try:
            actors = unreal.GameplayStatics.get_all_actors_of_class(world, unreal.Actor)
            root_names = [a.get_actor_label() or a.get_name() for a in (actors or [])[:80]]
        except Exception:
            root_names = []

    return {
        "sceneName": scene_name,
        "actors": collect_actors(world),
        "rootNames": root_names,
    }


def evaluate_state_heuristics(actors: list[dict[str, Any]]) -> list[dict[str, Any]]:
    violations: list[dict[str, Any]] = []
    for a in actors:
        name = a.get("name", "?")
        path = a.get("path", "")
        if a.get("hasNaN"):
            violations.append(
                {
                    "code": "nan_transform",
                    "severity": "error",
                    "message": f"Actor '{name}' has NaN/Inf transform.",
                    "implicatedAssets": [path] if path else [],
                }
            )
        pos = a.get("position") or {}
        floor_y = float(a.get("floorY", -500.0))
        if a.get("critical", True) and float(pos.get("z", 0.0)) < floor_y:
            # Unreal Z-up
            violations.append(
                {
                    "code": "below_floor",
                    "severity": "error",
                    "message": f"Actor '{name}' Z={pos.get('z')} is below floorY={floor_y}.",
                    "implicatedAssets": [path] if path else [],
                }
            )
        if a.get("critical", True) and not a.get("visible", False):
            violations.append(
                {
                    "code": "offscreen",
                    "severity": "warning",
                    "message": f"Critical actor '{name}' is outside the camera frustum (or no player controller).",
                    "implicatedAssets": [path] if path else [],
                }
            )
    return violations
