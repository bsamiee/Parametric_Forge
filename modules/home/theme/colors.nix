{
  flake.modules.homeManager.base =
    { lib, pkgs, ... }:
    let
      name = "dracula";
      color = hex: {
        inherit hex;
        r = lib.fromHexString (builtins.substring 1 2 hex);
        g = lib.fromHexString (builtins.substring 3 2 hex);
        b = lib.fromHexString (builtins.substring 5 2 hex);
      };
      colors = lib.mapAttrs (_: color);
      sgr = c: "38;2;${toString c.r};${toString c.g};${toString c.b}";

      # --- [PALETTE] --------------------------------------------------------------------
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
      brights = {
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
      tints = colors {
        overlay = "#37364D";
        diffAdd = "#122A18";
        diffAddEmph = "#213926";
        diffDel = "#3B1818";
        diffDelEmph = "#4C2726";
        searchCurrent = "#5A4E1E";
        modeNormal = "#50FA7B";
      };

      # --- [ROLES] ----------------------------------------------------------------------
      families = {
        surface = {
          base = palette.background;
          inherit (palette) surface;
          raised = palette.current_line;
          inherit (tints) overlay;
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
        inbox = {
          needs_you = palette.orange;
          failed = palette.red;
          done = palette.purple;
          working = palette.green;
          quiet = palette.subtle;
          new_output = palette.blue;
        };
        mode = {
          normal = tints.modeNormal;
          locked = palette.selection;
          tab = palette.magenta;
          pane = palette.purple;
          move = palette.purple;
          resize = palette.purple;
          scroll = palette.foreground;
          search = palette.foreground;
          entersearch = palette.foreground;
          session = palette.magenta;
          renametab = palette.magenta;
          renamepane = palette.purple;
          renamesession = palette.magenta;
          prompt = palette.foreground;
          tmux = palette.selection;
        };
        diff = {
          add = tints.diffAdd;
          addEmph = tints.diffAddEmph;
          del = tints.diffDel;
          delEmph = tints.diffDelEmph;
        };
        ui = {
          border = palette.subtle;
          match = tints.searchCurrent;
        };
      };
      git = color: ascii: { inherit color ascii; };
      roles = families // {
        git = {
          added = git families.state.success "[+]";
          staged = git families.state.success "[*]";
          modified = git families.state.info "[~]";
          deleted = git families.state.danger "[-]";
          untracked = git families.state.success "[?]";
          renamed = git families.accent.structural "[>]";
          typechange = git families.state.info "[~]";
          conflict = git families.accent.secondary "[!]";
          ahead = git families.state.success "[^]";
          behind = git families.state.warning "[v]";
          diverged = git families.state.attention "[%]";
          stashed = git families.text.muted "[$]";
          clean = git families.state.success "[=]";
        };
      };

      # --- [ICONS] ----------------------------------------------------------------------
      icons = {
        process = {
          python = "󰌠";
          node = "󰎙";
          ssh = "󰣀";
          nix = "󱄅";
          container = builtins.fromJSON ''"\uf4b7"'';
        };
        alphabet = {
          running.glyph = builtins.fromJSON ''"\uea71"'';
          failure.glyph = builtins.fromJSON ''"\uea87"'';
        };
      };

      # --- [TMTHEME] --------------------------------------------------------------------
      scope = name: scope: color: extra: {
        inherit name scope;
        settings = {
          foreground = color.hex;
        }
        // extra;
      };
      tmTheme = lib.generators.toPlist { escape = true; } {
        name = lib.strings.toSentenceCase name;
        settings = [
          {
            settings = lib.mapAttrs (_: c: c.hex) {
              background = roles.surface.base;
              foreground = roles.text.primary;
              caret = roles.text.primary;
              selection = roles.surface.selected;
              lineHighlight = roles.surface.raised;
              invisibles = roles.surface.selected;
              gutterForeground = roles.text.subtle;
              findHighlight = roles.ui.match;
              findHighlightForeground = roles.text.primary;
              misspelling = roles.state.danger;
            };
          }
          (scope "Comment" "comment, punctuation.definition.comment" palette.comment {
            fontStyle = "italic";
          })
          (scope "String" "string" palette.yellow { })
          (scope "Escape" "constant.character.escape" palette.orange { })
          (scope "Number" "constant.numeric" palette.purple { })
          (scope "Constant" "constant.language, constant.character, constant.other" palette.purple { })
          (scope "Keyword" "keyword, storage, storage.type, storage.modifier" palette.pink { })
          (scope "Operator" "keyword.operator, punctuation.accessor" palette.subtle { })
          (scope "Punctuation" "punctuation" palette.subtle { })
          (scope "Function" "entity.name.function, support.function" palette.green { })
          (scope "Type"
            "entity.name.class, entity.name.type, entity.other.inherited-class, support.type, support.class"
            palette.cyan
            { }
          )
          (scope "Variable" "variable, support.variable" palette.blue { })
          (scope "Parameter" "variable.parameter" palette.blue { fontStyle = "italic"; })
          (scope "Attribute" "entity.other.attribute-name" palette.magenta { fontStyle = "italic"; })
          (scope "Tag" "entity.name.tag" palette.magenta { })
          (scope "Heading" "markup.heading" palette.purple { fontStyle = "bold"; })
          (scope "Bold" "markup.bold" palette.orange { fontStyle = "bold"; })
          (scope "Italic" "markup.italic" palette.yellow { fontStyle = "italic"; })
          (scope "Link" "markup.underline.link" palette.blue { })
          (scope "Inserted" "markup.inserted" palette.green { })
          (scope "Deleted" "markup.deleted" palette.red { })
          (scope "Invalid" "invalid" palette.foreground { background = palette.red.hex; })
        ];
      };

      # --- [PROJECTIONS] ----------------------------------------------------------------
      hexOf = lib.mapAttrs (_: c: c.hex);
      lsColors =
        [
          "di=1;${sgr palette.cyan}"
          "ln=${sgr palette.magenta}"
          "or=${sgr palette.red}"
          "mi=${sgr palette.red}"
          "ex=${sgr palette.green}"
        ]
        ++ map (k: "${k}=${sgr palette.yellow}") [
          "so"
          "pi"
          "bd"
          "cd"
        ]
        ++ map (k: "${k}=${sgr palette.orange}") [
          "su"
          "sg"
          "tw"
          "ow"
          "st"
        ]
        |> lib.concatStringsSep ":";
      projections = {
        tmThemeFile = pkgs.writeText "${name}.tmTheme" tmTheme;
        gitHex = lib.mapAttrs (_: g: {
          color = g.color.hex;
          inherit (g) ascii;
        }) roles.git;
        weztermColorScheme =
          hexOf {
            inherit (palette) foreground background;
            cursor_bg = palette.foreground;
            cursor_fg = palette.background;
            cursor_border = palette.foreground;
            selection_fg = palette.foreground;
            selection_bg = palette.selection;
          }
          // {
            ansi = map (n: palette.${n}.hex) [
              "background"
              "red"
              "green"
              "yellow"
              "blue"
              "magenta"
              "cyan"
              "foreground"
            ];
            brights = map (n: brights.${n}.hex) [
              "black"
              "red"
              "green"
              "yellow"
              "blue"
              "magenta"
              "cyan"
              "white"
            ];
          }
          //
            lib.concatMapAttrs
              (n: p: {
                "${n}_bg".Color = p.bg.hex;
                "${n}_fg".Color = p.fg.hex;
              })
              {
                quick_select_label = {
                  bg = roles.accent.structural;
                  fg = roles.text.inverse;
                };
                quick_select_match = {
                  bg = roles.surface.selected;
                  fg = roles.text.primary;
                };
                input_selector_label = {
                  bg = roles.surface.raised;
                  fg = roles.accent.primary;
                };
                launcher_label = {
                  bg = roles.surface.raised;
                  fg = roles.accent.primary;
                };
              };
        fzfColors = hexOf {
          fg = roles.text.primary;
          "fg+" = roles.text.inverse;
          bg = roles.surface.base;
          "bg+" = roles.focus.active;
          selected-fg = roles.text.inverse;
          selected-bg = roles.focus.active;
          hl = roles.state.success;
          "hl+" = roles.accent.secondary;
          info = roles.text.muted;
          marker = roles.state.success;
          prompt = roles.accent.secondary;
          spinner = roles.state.success;
          pointer = roles.accent.secondary;
          header = roles.text.muted;
          gutter = roles.surface.base;
          border = roles.accent.primary;
          separator = roles.accent.tertiary;
          scrollbar = roles.accent.tertiary;
          label = roles.accent.secondary;
          query = roles.text.primary;
        };
        jqColors = {
          null = sgr roles.text.muted;
          false = sgr roles.state.danger;
          true = sgr roles.state.success;
          numbers = sgr palette.purple;
          strings = sgr palette.yellow;
          arrays = sgr roles.text.subtle;
          objects = sgr roles.text.subtle;
          objectKeys = "1;${sgr roles.accent.primary}";
        };
        blameRamp =
          [
            roles.surface.base
            roles.surface.raised
            roles.surface.overlay
            roles.surface.selected
          ]
          |> lib.concatMapStringsSep " " (c: c.hex);
      };
    in
    {
      # --- [EXPORTS] --------------------------------------------------------------------
      options.local.theme = lib.mkOption {
        readOnly = true;
        type = lib.types.raw;
        default = {
          inherit
            name
            palette
            roles
            icons
            projections
            ;
        };
      };

      config.home.sessionVariables.LS_COLORS = lsColors;
    };
}
