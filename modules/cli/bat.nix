let
  # Both pagers quit on Ctrl-C, so an interrupted preview never leaves a stopped less
  pager = "less -K";
in
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers = {
    bat =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        theme,
        wlib,
        ...
      }:
      let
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
        imports = [ wlib.wrapperModules.bat ];
        package = lib.mkOverride 900 (pkgFor "bat");
        settings = {
          theme = theme.name;
          style = "default,-snip";
          wrap = "word";
          # Control bytes and bidi characters of untrusted files never reach the terminal
          sanitize = "auto";
          italic-text = "always";
        };
        themes."${theme.name}.tmTheme" = tmTheme;
        envDefault.BAT_PAGER = pager;
        buildCommand.preBakeCache.data = lib.mkForce ''
          ${lib.getExe pkgs.buildPackages.bat} cache --build \
            --source "${placeholder config.constructFiles.generatedConfig.output}/${config.binName}-config" \
            --target "${placeholder config.constructFiles.generatedConfig.output}/${config.binName}-cache"
        '';
      };

    delta =
      {
        lib,
        pkgFor,
        pkgs,
        wrapped,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "delta");
        env.XDG_CACHE_HOME = pkgs.linkFarm "delta-bat-cache" {
          bat = "${wrapped.bat}/bat-cache";
        };
        envDefault.BAT_PAGER = pager;
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.bat ];

      # --- [BAT]

      # Man pages arrive as backspace overstrikes, which sanitizing would replace
      home.sessionVariables.MANPAGER = "bat -plman --sanitize=never";
    };
}
