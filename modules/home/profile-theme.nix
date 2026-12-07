{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      colorType = lib.types.submodule {
        options = {
          hex = lib.mkOption { type = lib.types.str; };
          r = lib.mkOption { type = lib.types.int; };
          g = lib.mkOption { type = lib.types.int; };
          b = lib.mkOption { type = lib.types.int; };
        };
      };
      byte = s: i: builtins.substring i 2 s |> lib.fromHexString;
      mkColor =
        raw:
        let
          hex = lib.toUpper raw;
        in
        {
          inherit hex;
          r = byte hex 1;
          g = byte hex 3;
          b = byte hex 5;
        };
      colors = lib.mapAttrs (_: mkColor);
      sgr = c: "38;2;${toString c.r};${toString c.g};${toString c.b}";

      # --- [PALETTE]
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
      derived = colors {
        overlay = "#37364D";
        diffAdd = "#122A18";
        diffAddEmph = "#213926";
        diffDel = "#3B1818";
        diffDelEmph = "#4C2726";
        searchCurrent = "#5A4E1E";
        modeNormal = "#50FA7B";
      };

      # --- [ROLES]
      families = {
        surface = {
          base = palette.background;
          inherit (palette) surface;
          raised = palette.current_line;
          inherit (derived) overlay;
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
          normal = derived.modeNormal;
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
          add = derived.diffAdd;
          addEmph = derived.diffAddEmph;
          del = derived.diffDel;
          delEmph = derived.diffDelEmph;
        };
        ui = {
          border = palette.subtle;
          match = derived.searchCurrent;
        };
      };
      mkGit = color: ascii: { inherit color ascii; };
      roles = families // {
        git = {
          added = mkGit families.state.success "[+]";
          staged = mkGit families.state.success "[*]";
          modified = mkGit families.state.info "[~]";
          deleted = mkGit families.state.danger "[-]";
          untracked = mkGit families.state.success "[?]";
          renamed = mkGit families.accent.structural "[>]";
          typechange = mkGit families.state.info "[~]";
          conflict = mkGit families.accent.secondary "[!]";
          ahead = mkGit families.state.success "[^]";
          behind = mkGit families.state.warning "[v]";
          diverged = mkGit families.state.attention "[%]";
          stashed = mkGit families.text.muted "[$]";
          clean = mkGit families.state.success "[=]";
        };
      };

      ansi16 = {
        inherit (palette)
          red
          green
          yellow
          blue
          magenta
          cyan
          ;
        black = palette.background;
        white = palette.foreground;
      }
      // lib.mapAttrs' (n: v: lib.nameValuePair "bright${lib.strings.toSentenceCase n}" v) brights;

      # --- [ICONS]
      icons = {
        process = {
          python = "󰌠";
          node = "󰎙";
          ssh = "󰣀";
          nix = "󱄅";
          container = builtins.fromJSON ''"\uf4b7"'';
        };
        alphabet = lib.mapAttrs (_: row: {
          glyph = builtins.fromJSON ''"\u${row.codepoint}"'';
          inherit (row) ascii;
        }) config.local.typography.catalog."Symbols Nerd Font Mono".statusAlphabet;
      };

      # --- [TMTHEME]
      scope = name: scope: color: extra: {
        inherit name scope;
        settings = {
          foreground = color.hex;
        }
        // extra;
      };
      tmTheme = lib.generators.toPlist { escape = true; } {
        name = "Dracula";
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

      # --- [PROJECTIONS]
      projections = {
        tmThemeFile = pkgs.writeText "dracula.tmTheme" tmTheme;
        gitHex = lib.mapAttrs (_: g: {
          color = g.color.hex;
          inherit (g) ascii;
        }) roles.git;
        weztermColorScheme =
          let
            labeled = lib.concatMapAttrs (
              n: p: {
                "${n}_bg".Color = p.bg.hex;
                "${n}_fg".Color = p.fg.hex;
              }
            );
            slots = map (k: ansi16.${k}.hex);
          in
          lib.mapAttrs (_: c: c.hex) {
            inherit (palette) foreground background;
            cursor_bg = palette.foreground;
            cursor_fg = palette.background;
            cursor_border = palette.foreground;
            selection_fg = palette.foreground;
            selection_bg = palette.selection;
          }
          // {
            ansi = slots [
              "black"
              "red"
              "green"
              "yellow"
              "blue"
              "magenta"
              "cyan"
              "white"
            ];
            brights = slots [
              "brightBlack"
              "brightRed"
              "brightGreen"
              "brightYellow"
              "brightBlue"
              "brightMagenta"
              "brightCyan"
              "brightWhite"
            ];
          }
          // labeled {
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
        fzfColors = lib.mapAttrs (_: c: c.hex) {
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
          preview-fg = roles.text.primary;
          preview-scrollbar = roles.accent.tertiary;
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
      options.local.theme = lib.mkOption {
        readOnly = true;
        type = lib.types.submodule {
          options = {
            name = lib.mkOption { type = lib.types.str; };
            palette = lib.mkOption { type = lib.types.attrsOf colorType; };
            roles = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything); };
            icons = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything); };
            projections = lib.mkOption {
              type = lib.types.submodule {
                options = {
                  tmThemeFile = lib.mkOption { type = lib.types.package; };
                  gitHex = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.str); };
                  weztermColorScheme = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
                  fzfColors = lib.mkOption { type = lib.types.attrsOf lib.types.str; };
                  jqColors = lib.mkOption { type = lib.types.attrsOf lib.types.str; };
                  lsColors = lib.mkOption { type = lib.types.str; };
                  blameRamp = lib.mkOption { type = lib.types.str; };
                };
              };
            };
          };
        };
        default = {
          name = "dracula";
          inherit
            palette
            roles
            icons
            projections
            ;
        };
      };

      config.home.sessionVariables.LS_COLORS = projections.lsColors;
    };
}
