{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local.theme) palette roles;
      fg = color: { foreground = color.hex; };
      fgBold = color: fg color // { is_bold = true; };
      fgKeys = color: keys: lib.genAttrs keys (_: fg color);

      # --- [THEME] ----------------------------------------------------------------------
      ezaTheme = {
        filekinds =
          fgKeys roles.text.muted [
            "pipe"
            "socket"
          ]
          // fgKeys roles.state.danger [
            "block_device"
            "char_device"
          ]
          // {
            normal = fg roles.text.primary;
            directory = fgBold roles.accent.primary;
            symlink = fg roles.accent.structural;
            special = fg roles.accent.secondary;
            executable = fgBold roles.state.success;
            mount_point = fg roles.state.attention;
          };
        perms =
          fgKeys roles.text.primary [
            "user_read"
            "group_read"
            "other_read"
            "attribute"
          ]
          // fgKeys roles.state.attention [
            "user_write"
            "group_write"
            "other_write"
          ]
          // fgKeys roles.state.success [
            "user_execute_file"
            "user_execute_other"
            "group_execute"
            "other_execute"
          ]
          // {
            special_user_file = fg roles.accent.secondary;
            special_other = fg roles.text.muted;
          };
        size =
          fgKeys roles.text.primary [
            "number_byte"
            "number_kilo"
            "unit_byte"
          ]
          // fgKeys roles.accent.primary [
            "number_mega"
            "unit_kilo"
          ]
          // fgKeys roles.accent.tertiary [
            "number_giga"
            "number_huge"
            "unit_mega"
            "unit_giga"
          ]
          // {
            major = fgBold palette.yellow;
            minor = fg roles.accent.structural;
            unit_huge = fg roles.state.attention;
          };
        users =
          fgKeys roles.text.primary [
            "user_you"
            "group_yours"
          ]
          // {
            user_root = fgBold roles.state.danger;
            user_other = fg roles.accent.secondary;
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
          selinux =
            fgKeys roles.accent.secondary [
              "role"
              "range"
            ]
            // {
              colon = fg roles.text.muted;
              user = fg roles.text.primary;
              typ = fg palette.yellow;
            };
        };
        file_type =
          fgKeys roles.state.attention [
            "image"
            "source"
          ]
          // fgKeys roles.state.success [
            "music"
            "lossless"
          ]
          // {
            video = fg roles.accent.tertiary;
            crypto = fg roles.accent.structural;
            document = fg roles.text.muted;
            compressed = fg roles.accent.secondary;
            temp = fg roles.state.danger;
            compiled = fg roles.accent.primary;
            build = fg palette.yellow;
          };
        punctuation = fg roles.text.muted;
        date = fg roles.accent.tertiary;
        inode = fg roles.surface.selected;
        header = fgBold roles.accent.primary;
        octal = fg palette.yellow;
        broken_symlink = fg roles.state.danger // {
          is_underline = true;
        };
      }
      // fgKeys roles.accent.structural [
        "blocks"
        "flags"
        "symlink_path"
      ]
      // fgKeys roles.state.attention [
        "control_char"
        "broken_path_overlay"
      ];
    in
    {
      home.sessionVariables = lib.optionalAttrs isDarwin {
        EZA_CONFIG_DIR = "${config.xdg.configHome}/eza";
      };

      programs = {
        # --- [EZA] ----------------------------------------------------------------------
        eza = {
          enable = true;
          git = true;
          icons = "auto";
          extraOptions = [ "--group-directories-first" ];
          theme = ezaTheme;
        };

        # --- [ALIASES] ------------------------------------------------------------------
        zsh.shellAliases.ls = "eza -la --header --no-user --time-style=relative";
      };
    };
}
