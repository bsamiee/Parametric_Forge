"""Startup module turning on Blender's developer interface, script auto-run, and experimental features."""

import bpy  # ty: ignore[import-not-found]

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Sets the developer preferences at each launch, factory startups included."""
    preferences = bpy.context.preferences
    preferences.view.show_developer_ui = True
    preferences.view.show_tooltips_python = True
    preferences.filepaths.use_scripts_auto_execute = True
    experimental = preferences.experimental
    experimental.use_new_curves_tools = True
    experimental.use_3d_texture_paint = True
    experimental.use_extended_asset_browser = True
    experimental.use_shader_node_previews = True
    experimental.use_extensions_debug = True
    experimental.show_asset_debug_info = True
    experimental.use_cycles_debug = True
    experimental.use_eevee_debug = True
    experimental.use_viewport_debug = True
