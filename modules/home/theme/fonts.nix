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

      # --- [FAMILY_CATALOG]
      selectPaths =
        package: paths:
        (pkgs.linkFarm "${package.pname}-${package.version}" (
          lib.genAttrs paths (path: "${package}/${path}")
        )).overrideAttrs
          (old: {
            inherit (package) meta;
            buildCommand = old.buildCommand + ''
              for path in ${lib.escapeShellArgs paths}; do
                [[ -e "$out/$path" ]] || { echo "${package.pname}: selected font path missing: $path" >&2; exit 1; }
              done
            '';
          });
      notoArabic = selectPaths pkgs.noto-fonts (
        map (name: "share/fonts/noto/${name}.ttf") [
          "NotoNaskhArabic"
          "NotoSansArabic"
        ]
      );
      geist = selectPaths pkgs.geist-font (
        map (name: "share/fonts/truetype/${name}[wght].ttf") [
          "Geist"
          "Geist-Italic"
          "GeistMono"
          "GeistMono-Italic"
        ]
      );
      googleArabic =
        let
          base = "https://raw.githubusercontent.com/google/fonts/4662aa00aa3cbe69de11428b65ead922c2ab9683/ofl";
          ttf =
            name: path: hash:
            pkgs.fetchurl {
              inherit name hash;
              url = "${base}/${path}";
            };
        in
        pkgs.linkFarm "google-arabic-fonts" {
          "share/fonts/truetype/MarkaziText[wght].ttf" =
            ttf "MarkaziText-wght.ttf" "markazitext/MarkaziText%5Bwght%5D.ttf"
              "sha256-QktzMWgRYP8qSyCb/DVuqVZNQpp9rqQ+5Nwo3o/0+f4=";
          "share/fonts/truetype/ReemKufi[wght].ttf" =
            ttf "ReemKufi-wght.ttf" "reemkufi/ReemKufi%5Bwght%5D.ttf"
              "sha256-M+rRmGzUjBOMTZBsnlpjQYdyaEYfl2I0CaIBTeHNSqQ=";
          "share/fonts/truetype/Qahiri-Regular.ttf" =
            ttf "Qahiri-Regular.ttf" "qahiri/Qahiri-Regular.ttf"
              "sha256-nE2M+6e2Y9rX7u61KmJXSfPh9exHKgpjM+FoSi9D298=";
        };
      statusAlphabet = {
        running = {
          codepoint = "ea71";
          ascii = "[>]";
        };
        failure = {
          codepoint = "ea87";
          ascii = "[X]";
        };
      };
      catalog = {
        "Geist Mono" = {
          package = geist;
          lineHeight = 0.95;
        };
        Geist.package = geist;
        "Symbols Nerd Font Mono" = {
          package = selectPaths pkgs.nerd-fonts.symbols-only [
            "share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
          ];
          inherit statusAlphabet;
        };
        "Scheherazade New".package = pkgs.local.scheherazade-new;
        "Noto Naskh Arabic".package = notoArabic;
        "Noto Sans Arabic".package = notoArabic;
        "Markazi Text".package = googleArabic;
        "Reem Kufi".package = googleArabic;
        Qahiri.package = googleArabic;
      };

      # --- [ROLES_CHAINS_SURFACES]
      roles = {
        mono = "Geist Mono";
        sans = "Geist";
        symbols = "Symbols Nerd Font Mono";
        scripts = {
          naskh = [
            "Scheherazade New"
            "Noto Naskh Arabic"
          ];
          sans = [
            "Noto Sans Arabic"
          ];
        };
        emoji = if isDarwin then "Apple Color Emoji" else "Noto Color Emoji";
        # Platform fallbacks close arrow, math, technical, shape, braille, and dingbat blocks earlier families lack.
        gaps =
          if isDarwin then
            [
              "Apple Symbols"
              "STIX Two Math"
              "Zapf Dingbats"
              "SF Pro"
            ]
          else
            [
              "Noto Sans Symbols 2"
              "STIX Two Math"
              "DejaVu Sans"
            ];
      };
      chains.mono = [
        roles.mono
        roles.symbols
      ]
      ++ roles.scripts.naskh
      ++ [ roles.emoji ]
      ++ roles.gaps;

      surfaces = {
        quicklook = {
          family = "mono";
          size = 15.0;
        };
        terminal = {
          family = "mono";
          size = 13.0;
          leading = catalog.${roles.mono}.lineHeight;
        };
      };
    in
    {
      options.local.typography = lib.mkOption {
        readOnly = true;
        type = lib.types.submodule {
          options = {
            catalog = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything); };
            roles = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
            chains = lib.mkOption { type = lib.types.attrsOf (lib.types.listOf lib.types.str); };
            surfaces = lib.mkOption { type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything); };
            projections = lib.mkOption {
              type = lib.types.submodule {
                options = {
                  luaFont = lib.mkOption {
                    type = lib.types.submodule {
                      options = {
                        chain = lib.mkOption { type = lib.types.listOf lib.types.str; };
                        size = lib.mkOption { type = lib.types.number; };
                        line_height = lib.mkOption { type = lib.types.number; };
                      };
                    };
                  };
                  fastfetchLabel = lib.mkOption { type = lib.types.str; };
                };
              };
            };
          };
        };
        default = {
          inherit
            catalog
            roles
            chains
            surfaces
            ;
          projections = {
            luaFont = {
              chain = chains.mono;
              inherit (surfaces.terminal) size;
              line_height = surfaces.terminal.leading;
            };
            fastfetchLabel = "${roles.mono} ${toString (builtins.floor surfaces.terminal.size)}pt";
          };
        };
      };

      config = lib.mkIf config.local.host.hasGui {
        home.packages = catalog |> lib.mapAttrsToList (_: row: row.package) |> lib.unique;

        # --- [FONTCONFIG]
        fonts.fontconfig = {
          enable = true;
          defaultFonts = {
            monospace = chains.mono;
            sansSerif = [ roles.sans ] ++ roles.scripts.sans;
            serif = roles.scripts.naskh;
            emoji = [ roles.emoji ];
          };
        };
        xdg.configFile."fontconfig/fonts.conf" = lib.mkIf isDarwin {
          source = (pkgs.formats.xml { }).generate "fonts.conf" {
            fontconfig = {
              include =
                map
                  (path: {
                    "@ignore_missing" = "yes";
                    "#text" = path;
                  })
                  [
                    "${pkgs.fontconfig.out}/etc/fonts/fonts.conf"
                    "${pkgs.fontconfig.out}/etc/fonts/conf.d"
                  ];
              dir = [
                "/System/Library/Fonts"
                "/Library/Fonts"
                "${config.home.homeDirectory}/Library/Fonts"
              ];
              cachedir = "${config.xdg.cacheHome}/fontconfig";
              selectfont.rejectfont.glob = "${config.home.homeDirectory}/Library/Fonts/HomeManager/*";
            };
          };
        };
      };
    };
}
