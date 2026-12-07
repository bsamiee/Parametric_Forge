{
  config,
  ...
}:
let
  inherit (config.local.theme) roles palette;
  fg = color: { foreground = color.hex; };
  fgBold = color: fg color // { is_bold = true; };

  ezaTheme = {
    filekinds = {
      normal = fg roles.text.primary;
      directory = fgBold roles.accent.primary;
      symlink = fg roles.accent.structural;
      pipe = fg roles.text.muted;
      block_device = fg roles.state.danger;
      char_device = fg roles.state.danger;
      socket = fg roles.text.muted;
      special = fg roles.accent.secondary;
      executable = fgBold roles.state.success;
      mount_point = fg roles.state.attention;
    };
    perms = {
      user_read = fg roles.text.primary;
      user_write = fg roles.state.attention;
      user_execute_file = fg roles.state.success;
      user_execute_other = fg roles.state.success;
      group_read = fg roles.text.primary;
      group_write = fg roles.state.attention;
      group_execute = fg roles.state.success;
      other_read = fg roles.text.primary;
      other_write = fg roles.state.attention;
      other_execute = fg roles.state.success;
      special_user_file = fg roles.accent.secondary;
      special_other = fg roles.text.muted;
      attribute = fg roles.text.primary;
    };
    size = {
      major = fgBold palette.yellow;
      minor = fg roles.accent.structural;
      number_byte = fg roles.text.primary;
      number_kilo = fg roles.text.primary;
      number_mega = fg roles.accent.primary;
      number_giga = fg roles.accent.tertiary;
      number_huge = fg roles.accent.tertiary;
      unit_byte = fg roles.text.primary;
      unit_kilo = fg roles.accent.primary;
      unit_mega = fg roles.accent.tertiary;
      unit_giga = fg roles.accent.tertiary;
      unit_huge = fg roles.state.attention;
    };
    users = {
      user_you = fg roles.text.primary;
      user_root = fgBold roles.state.danger;
      user_other = fg roles.accent.secondary;
      group_yours = fg roles.text.primary;
      group_other = fg roles.text.muted;
      group_root = fg roles.state.danger;
    };
    links = {
      normal = fg roles.accent.structural;
      multi_link_file = fg roles.state.attention;
    };
    git = {
      new = fg roles.git.added.color;
      modified = fg roles.git.modified.color;
      deleted = fg roles.git.deleted.color;
      renamed = fg roles.git.renamed.color;
      typechange = fg roles.git.typechange.color;
      ignored = fg roles.text.muted // {
        is_dimmed = true;
      };
      conflicted = fgBold roles.git.conflict.color;
    };
    git_repo = {
      branch_main = fg roles.text.primary;
      branch_other = fg roles.accent.secondary;
      git_clean = fg roles.git.clean.color;
      git_dirty = fg roles.state.danger;
    };
    security_context = {
      none = fg roles.text.muted;
      selinux = {
        colon = fg roles.text.muted;
        user = fg roles.text.primary;
        role = fg roles.accent.secondary;
        typ = fg palette.yellow;
        range = fg roles.accent.secondary;
      };
    };
    file_type = {
      image = fg roles.state.attention;
      video = fg roles.accent.tertiary;
      music = fg roles.state.success;
      lossless = fg roles.state.success;
      crypto = fg roles.accent.structural;
      document = fg roles.text.muted;
      compressed = fg roles.accent.secondary;
      temp = fg roles.state.danger;
      compiled = fg roles.accent.primary;
      build = fg palette.yellow;
      source = fg roles.state.attention;
    };
    punctuation = fg roles.text.muted;
    date = fg roles.accent.tertiary;
    inode = fg roles.surface.selected;
    blocks = fg roles.accent.structural;
    header = fgBold roles.accent.primary;
    octal = fg palette.yellow;
    flags = fg roles.accent.structural;
    control_char = fg roles.state.attention;
    symlink_path = fg roles.accent.structural;
    broken_symlink = fg roles.state.danger // {
      is_underline = true;
    };
    broken_path_overlay = fg roles.state.attention;
  };
in
{
  programs.eza = {
    enable = true;
    git = true;
    icons = "auto";
    extraOptions = [
      "--group-directories-first"
    ];
    theme = ezaTheme;
  };

  home.sessionVariables.EZA_CONFIG_DIR = "${config.xdg.configHome}/eza";
}
