"""Startup module enabling Blender's developer tools, script auto-run, hardware video decoding, raytraced shadows, and experimental features."""

from types import MappingProxyType

import bpy

# --- [CONSTANTS] ------------------------------------------------------------------------

ENABLED = MappingProxyType({
    "view": ("show_developer_ui", "show_tooltips_python"),
    "filepaths": ("use_scripts_auto_execute",),
    "system": ("use_rt_shadows", "use_hardware_video_decoding"),
    # Leave legacy fallbacks and disabling workarounds at the user's preference.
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
        "use_paint_debug",
        "use_video_decoding_debug",
        "use_recompute_usercount_on_save_debug",
    ),
})

# --- [COMPOSITION] ----------------------------------------------------------------------


def register() -> None:
    """Sets each listed preference the running build declares and allows, at every launch."""
    preferences = bpy.context.preferences
    for section, flags in ENABLED.items():
        group = getattr(preferences, section)
        for flag in flags:
            if flag in group.bl_rna.properties and not group.is_property_readonly(flag) and not getattr(group, flag):
                setattr(group, flag, True)
