{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      inherit (roles) syntax;
      scope = name: scope: color: extra: {
        inherit name scope;
        settings = {
          foreground = color.hex;
        }
        // extra;
      };
      tmTheme = pkgs.writeText "${theme.name}.tmTheme" (
        lib.generators.toPlist { escape = true; } {
          name = lib.strings.toSentenceCase theme.name;
          settings = [
            {
              settings = theme.hexOf {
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
            (scope "Comment" "comment, punctuation.definition.comment" syntax.comment {
              fontStyle = "italic";
            })
            (scope "String" "string" syntax.string { })
            (scope "Escape" "constant.character.escape" syntax.escape { })
            (scope "Number" "constant.numeric" syntax.number { })
            (scope "Constant" "constant.language, constant.character, constant.other" syntax.constant { })
            (scope "Keyword" "keyword, storage, storage.type, storage.modifier" syntax.keyword { })
            (scope "Operator" "keyword.operator, punctuation.accessor" syntax.operator { })
            (scope "Punctuation" "punctuation" syntax.punctuation { })
            (scope "Function" "entity.name.function, support.function" syntax.function { })
            (scope "Type"
              "entity.name.class, entity.name.type, entity.other.inherited-class, support.type, support.class"
              syntax.type
              { }
            )
            (scope "Variable" "variable, support.variable" syntax.variable { })
            (scope "Parameter" "variable.parameter" syntax.variable { fontStyle = "italic"; })
            (scope "Attribute" "entity.other.attribute-name" syntax.attribute { fontStyle = "italic"; })
            (scope "Tag" "entity.name.tag" syntax.tag { })
            (scope "Heading" "markup.heading" syntax.heading { fontStyle = "bold"; })
            (scope "Bold" "markup.bold" syntax.bold { fontStyle = "bold"; })
            (scope "Italic" "markup.italic" syntax.italic { fontStyle = "italic"; })
            (scope "Link" "markup.underline.link" syntax.link { })
            (scope "Inserted" "markup.inserted" syntax.inserted { })
            (scope "Deleted" "markup.deleted" syntax.deleted { })
            (scope "Invalid" "invalid" roles.text.inverse { background = syntax.invalid.hex; })
          ];
        }
      );
    in
    {

      # --- [BAT] ------------------------------------------------------------------------

      programs.bat = {
        enable = true;
        config = {
          theme = theme.name;
          style = "default,-snip";
          wrap = "word";
          sanitize = "auto";
          italic-text = "always";
          pager = "less -K";
        };
        themes.${theme.name}.src = tmTheme;
      };

      # Man pages arrive as backspace overstrikes, which sanitizing would replace
      home.sessionVariables.MANPAGER = "bat -plman --sanitize=never";
    };
}
