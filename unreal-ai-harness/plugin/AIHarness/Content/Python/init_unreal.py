"""
Auto-run on Editor startup when AIHarness plugin Content/Python is mounted.
Requires AIHarness.uplugin CanContainContent=true and Python Editor Script Plugin enabled.
"""

from __future__ import annotations

import traceback


def _register_menus() -> None:
    import unreal  # type: ignore

    menus = unreal.ToolMenus.get()
    tools = menus.find_menu("LevelEditor.MainMenu.Tools")
    if tools is None:
        unreal.log_warning("[AIHarness] Could not find LevelEditor.MainMenu.Tools")
        return

    section = "AIHarness"
    tools.add_section(section, "AI Harness")

    def _add(label: str, command: str) -> None:
        entry = unreal.ToolMenuEntry(
            name=label.replace(" ", ""),
            type=unreal.MultiBlockType.MENU_ENTRY,
        )
        entry.set_label(label)
        entry.set_tool_tip("Unreal AI Harness")
        entry.set_string_command(
            type=unreal.ToolMenuStringCommandType.PYTHON,
            custom_type=unreal.Name(""),
            string=command,
        )
        tools.add_menu_entry(section, entry)

    _add("AI Harness Status", "import harness.window; harness.window.show()")
    _add("AI Harness Capture Now", "import harness.window; harness.window.capture_now()")
    _add("AI Harness Restart Bridge", "import harness.window; harness.window.restart_bridge()")

    menus.refresh_all_widgets()
    unreal.log("[AIHarness] Menu registered under Tools")


def _startup() -> None:
    try:
        from harness import bridge

        bridge.start()
        _register_menus()
    except Exception:
        try:
            import unreal  # type: ignore

            unreal.log_error("[AIHarness] Startup failed:\n" + traceback.format_exc())
        except Exception:
            traceback.print_exc()


_startup()
