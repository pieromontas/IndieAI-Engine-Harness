"""Status helpers for Tools -> AI Harness menu."""

from __future__ import annotations

from . import bridge
from . import capture as capture_mod
from . import paths


def show() -> None:
    """Log harness status to the Output Log (Python has no free EditorUtilityWidget required)."""
    try:
        import unreal  # type: ignore
    except Exception:
        print(_status_text())
        return

    unreal.log(_status_text())
    unreal.log(
        "[AIHarness] Tip: tag actors with 'HarnessProbe', put scenarios in AIHarness/scenarios/*.json, "
        "MCP port defaults to 8788."
    )


def capture_now() -> None:
    def _done(result: dict) -> None:
        bridge.set_last_run_id(result.get("runId") or "")
        try:
            import unreal  # type: ignore

            unreal.log(
                f"[AIHarness] Captured → {result.get('imagePath')} "
                f"(violations: {len(result.get('violations') or [])})"
            )
        except Exception:
            print(result)

    try:
        import unreal  # type: ignore

        unreal.log("[AIHarness] Capture requested (async)…")
    except Exception:
        pass
    capture_mod.request_capture(_done)


def restart_bridge() -> None:
    bridge.restart()
    show()


def _status_text() -> str:
    listening = bridge.is_listening()
    return (
        f"[AIHarness] {'Listening' if listening else 'NOT listening'} on port {bridge.get_port()} | "
        f"clients={bridge.client_count()} | lastRun={bridge.get_last_run_id() or '—'} | "
        f"root={paths.harness_root()} | err={bridge.get_last_error() or 'none'}"
    )
