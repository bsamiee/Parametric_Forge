{
  lib,
  theme,
  ...
}: let
  inherit (theme) roles palette;
  c = {
    bg = roles.surface.base;
    surface = roles.surface.surface;
    selected = roles.surface.selected;
    fg = roles.text.primary;
    subtle = roles.text.subtle;
    muted = roles.text.muted;
    inverse = roles.text.inverse;
    focus = roles.accent.primary;
    accent2 = roles.accent.secondary;
    need = roles.inbox.needs_you;
    run = roles.inbox.working;
    idle = roles.state.info;
    fail = roles.inbox.failed;
    done = roles.inbox.done;
  };
  rgb = color: [color.r color.g color.b];
  slots = ["base" "background" "emphasis_0" "emphasis_1" "emphasis_2" "emphasis_3"];
  components = {
    text_unselected = ["subtle" "bg" "need" "run" "idle" "accent2"];
    text_selected = ["fg" "selected" "need" "run" "idle" "accent2"];
    ribbon_unselected = ["fg" "surface" "need" "run" "idle" "accent2"];
    ribbon_selected = ["inverse" "focus" "need" "run" "idle" "accent2"];
    ribbon_hover = ["fg" "selected" "need" "run" "idle" "accent2"];
    table_title = ["fg" "bg" "focus" "run" "idle" "accent2"];
    table_cell_unselected = ["fg" "bg" "subtle" "focus" "idle" "accent2"];
    table_cell_selected = ["fg" "selected" "focus" "run" "idle" "accent2"];
    list_unselected = ["fg" "bg" "subtle" "focus" "idle" "accent2"];
    list_selected = ["fg" "selected" "focus" "run" "idle" "accent2"];
    frame_unselected = ["muted" "bg" "need" "run" "idle" "accent2"];
    frame_selected = ["focus" "bg" "need" "run" "idle" "accent2"];
    frame_highlight = ["accent2" "bg" "need" "accent2" "idle" "run"];
    exit_code_success = ["done" "bg" "fg" "focus" "idle" "subtle"];
    exit_code_error = ["fail" "bg" "fg" "focus" "idle" "subtle"];
  };
  players = [palette.cyan palette.yellow palette.magenta palette.green palette.pink palette.orange palette.comment palette.red palette.purple palette.blue];
in {
  programs.zellij.themes.${theme.name}.themes.${theme.name} =
    lib.mapAttrs (_: shades: lib.listToAttrs (lib.zipListsWith (slot: role: lib.nameValuePair slot (rgb c.${role})) slots shades)) components
    // {multiplayer_user_colors = lib.listToAttrs (lib.imap1 (i: color: lib.nameValuePair "player_${toString i}" (rgb color)) players);};
}
