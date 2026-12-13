# /// script
# requires-python = "==3.13.*"
# dependencies = ["fake-bpy-module-latest"]
# [tool.ty.environment]
# python-platform = "darwin"
# ///
"""Set the developer interface and renderer defaults for a fresh Blender profile."""

from pathlib import Path

import bpy

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Seed supported preferences before a fresh profile has saved its choices."""
    match bpy.context.preferences:
        case bpy.types.Preferences(app_template="", is_dirty=False) as preferences if not (
            bpy.app.background or bpy.app.factory_startup or Path(bpy.utils.user_resource("CONFIG", path="userpref.blend")).exists(follow_symlinks=False)
        ):
            preferences.view.show_developer_ui = preferences.view.show_tooltips_python = True
            preferences.system.use_hardware_video_decoding = True
