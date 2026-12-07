"""Startup module turning on Blender's developer interface, script auto-run, and experimental features."""

import bpy  # ty: ignore[import-not-found]

# --- [CONSTANTS] ------------------------------------------------------------------------

EXPERIMENTAL = (
    "use_new_curves_tools",
    "use_3d_texture_paint",
    "use_extended_asset_browser",
    "use_shader_node_previews",
    "use_extensions_debug",
    "show_asset_debug_info",
    "use_cycles_debug",
    "use_eevee_debug",
    "use_viewport_debug",
)

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Sets the developer preferences at each launch, and each experimental flag the running build declares."""
    preferences = bpy.context.preferences
    preferences.view.show_developer_ui = True
    preferences.view.show_tooltips_python = True
    preferences.filepaths.use_scripts_auto_execute = True
    for flag in EXPERIMENTAL:
        if hasattr(preferences.experimental, flag):
            setattr(preferences.experimental, flag, True)
