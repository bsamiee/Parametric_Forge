"""Startup module turning on Blender's developer interface, script auto-run, raytraced Workbench shadows, and experimental features."""

import bpy  # ty: ignore[import-not-found]

# --- [CONSTANTS] ------------------------------------------------------------------------

ENABLED = {
    "view": ("show_developer_ui", "show_tooltips_python"),
    "filepaths": ("use_scripts_auto_execute",),
    "system": ("use_rt_shadows",),
    "experimental": (
        "use_new_curves_tools",
        "use_new_animfilter",
        "use_new_datablock_id_selector",
        "use_3d_texture_paint",
        "use_extended_asset_browser",
        "use_shader_node_previews",
        "use_extensions_debug",
        "show_asset_debug_info",
        "use_cycles_debug",
        "use_eevee_debug",
        "use_viewport_debug",
    ),
}

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Sets each listed preference the running build declares and allows, at every launch."""
    preferences = bpy.context.preferences
    for section, flags in ENABLED.items():
        group = getattr(preferences, section)
        for flag in flags:
            if hasattr(group, flag) and not group.is_property_readonly(flag):
                setattr(group, flag, True)
