"""Set the developer interface and renderer defaults for a fresh Blender profile."""

from pathlib import Path

import bpy

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Seed supported preferences before a fresh profile has saved its choices."""
    preferences = bpy.context.preferences
    if not (
        bpy.app.background
        or bpy.app.factory_startup
        or preferences.app_template
        or preferences.is_dirty
        or not (profile := bpy.utils.user_resource("CONFIG", path="userpref.blend"))
        or Path(profile).exists(follow_symlinks=False)
    ):
        preferences.view.show_developer_ui = preferences.view.show_tooltips_python = True
        preferences.system.use_hardware_video_decoding = True
