{
  flake.modules.homeManager.base =
    { lib, ... }:
    let

      # --- [PALETTE] --------------------------------------------------------------------

      name = "dracula";
      color =
        hex:
        let
          r = lib.fromHexString (builtins.substring 1 2 hex);
          g = lib.fromHexString (builtins.substring 3 2 hex);
          b = lib.fromHexString (builtins.substring 5 2 hex);
        in
        {
          inherit
            hex
            r
            g
            b
            ;
          sgr = "38;2;${toString r};${toString g};${toString b}";
        };
      colors = lib.mapAttrs (_: color);
      palette = colors {
        background = "#15131F";
        surface = "#1F1D2E";
        current_line = "#2A2839";
        selection = "#45425E";
        foreground = "#F8F8F2";
        subtle = "#9EA0BC";
        comment = "#857DB6";
        purple = "#9580FF";
        cyan = "#80FFEA";
        green = "#8AFF80";
        yellow = "#F0F05A";
        amber = "#F3AE51";
        orange = "#FF9E4A";
        red = "#FF5C72";
        magenta = "#FF79C6";
        pink = "#E98FBE";
        blue = "#5AB4FF";
      };

      # --- [ANSI] -----------------------------------------------------------------------

      ansi =
        lib.mapAttrs
          (
            _: slots:
            map (slot: slots.${slot}) [
              "black"
              "red"
              "green"
              "yellow"
              "blue"
              "magenta"
              "cyan"
              "white"
            ]
          )
          {
            normal = {
              black = palette.background;
              inherit (palette)
                red
                green
                yellow
                blue
                magenta
                cyan
                ;
              white = palette.foreground;
            };
            bright = {
              black = palette.comment;
            }
            // colors {
              red = "#FF7D89";
              green = "#A4FF9B";
              yellow = "#FFFF80";
              blue = "#7EC3FF";
              magenta = "#FF93CE";
              cyan = "#9FFFEE";
              white = "#FFFFFF";
            };
          };

      # --- [ROLES] ----------------------------------------------------------------------

      git = color: ascii: { inherit color ascii; };
      roles = {
        surface = {
          base = palette.background;
          inherit (palette) surface;
          raised = palette.current_line;
          overlay = color "#37364D";
          selected = palette.selection;
        };
        text = {
          primary = palette.foreground;
          inherit (palette) subtle;
          muted = palette.comment;
          inverse = palette.background;
        };
        accent = {
          primary = palette.cyan;
          secondary = palette.magenta;
          tertiary = palette.pink;
          structural = palette.purple;
        };
        state = {
          success = palette.green;
          warning = palette.amber;
          attention = palette.orange;
          danger = palette.red;
          info = palette.blue;
        };
        focus = {
          active = palette.cyan;
          inactive = palette.subtle;
        };
        syntax = {
          inherit (palette) comment;
          string = palette.yellow;
          escape = palette.orange;
          number = palette.purple;
          constant = palette.purple;
          keyword = palette.pink;
          operator = palette.subtle;
          punctuation = palette.subtle;
          function = palette.green;
          type = palette.cyan;
          variable = palette.blue;
          attribute = palette.magenta;
          tag = palette.magenta;
          heading = palette.purple;
          bold = palette.orange;
          italic = palette.yellow;
          link = palette.blue;
          inserted = palette.green;
          deleted = palette.red;
          invalid = palette.red;
        };
        diff = colors {
          add = "#122A18";
          addEmph = "#213926";
          del = "#3B1818";
          delEmph = "#4C2726";
        };
        ui = {
          border = palette.subtle;
          match = color "#5A4E1E";
        };
        # Sync topology takes the accent so a commit distance never reads as a worktree file count
        git = {
          added = git roles.state.success "[+]";
          staged = git roles.state.success "[*]";
          modified = git roles.state.info "[~]";
          deleted = git roles.state.danger "[-]";
          untracked = git roles.state.success "[?]";
          renamed = git roles.accent.structural "[>]";
          typechange = git roles.state.info "[~]";
          conflict = git roles.accent.secondary "[!]";
          ahead = git roles.accent.primary "[^]";
          behind = git roles.accent.primary "[v]";
          diverged = git roles.accent.primary "[%]";
          stashed = git roles.text.muted "[$]";
          clean = git roles.state.success "[=]";
        };
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.theme = lib.mkOption {
        readOnly = true;
        type = lib.types.raw;
        default = {
          inherit
            name
            palette
            ansi
            roles
            ;
        };
      };

      # --- [LS_COLORS] ------------------------------------------------------------------

      config.home.sessionVariables.LS_COLORS =
        [
          "di=1;${palette.cyan.sgr}"
          "ln=${palette.magenta.sgr}"
          "or=${palette.red.sgr}"
          "mi=${palette.red.sgr}"
          "ex=${palette.green.sgr}"
        ]
        ++ map (k: "${k}=${palette.yellow.sgr}") [
          "so"
          "pi"
          "bd"
          "cd"
        ]
        ++ map (k: "${k}=${palette.orange.sgr}") [
          "su"
          "sg"
          "tw"
          "ow"
          "st"
        ]
        |> lib.concatStringsSep ":";
    };
}
