"""Enables Blender developer UI and supported experimental flags."""

import bpy  # ty: ignore[import-not-found]

# --- [CONSTANTS] ------------------------------------------------------------------------

_EXPERIMENTAL_FLAGS = (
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


# --- [ENTRY] ----------------------------------------------------------------------------


def register() -> None:
    """Applies developer and experimental preferences when present."""
    preferences = bpy.context.preferences
    preferences.view.show_developer_ui = True
    preferences.view.show_tooltips_python = True
    preferences.filepaths.use_scripts_auto_execute = True
    experimental = preferences.experimental
    for name in _EXPERIMENTAL_FLAGS:
        if hasattr(experimental, name):
            setattr(experimental, name, True)
