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

      # --- [PATHS] ----------------------------------------------------------------------

      fontsConf = "${config.xdg.configHome}/fontconfig/fonts.conf";

      # --- [ROLES] ----------------------------------------------------------------------

      roles = {
        mono = "Geist Mono";
        sans = "Geist";
        system = "SF Pro";
        symbols = "Symbols Nerd Font Mono";
        scripts = {
          naskh = [
            "Scheherazade New"
            "Noto Naskh Arabic"
          ];
          sans = [ "Noto Sans Arabic" ];
        };
        emoji = "Apple Color Emoji";
        # System families cover the arrow, math, technical, shape, braille, and dingbat blocks the families above lack
        gaps = [
          "Apple Symbols"
          "STIX Two Math"
          "Zapf Dingbats"
          roles.system
        ];
      };
      chains.mono = [
        roles.mono
        roles.symbols
      ]
      ++ roles.scripts.naskh
      ++ [ roles.emoji ]
      ++ roles.gaps;

      # --- [SURFACES] -------------------------------------------------------------------

      surfaces = {
        quicklook.size = 15.0;
        terminal = {
          size = 13.0;
          leading = 0.95;
        };
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.typography = lib.mkOption {
        readOnly = true;
        type = lib.types.raw;
        default = {
          inherit roles chains surfaces;
        };
      };

      # --- [FONTS] ----------------------------------------------------------------------

      config = lib.mkIf isDarwin {

        # --- [PACKAGES]

        home.packages =
          let
            selectPaths =
              package: paths:
              (pkgs.linkFarm "${package.pname}-${package.version}" (
                lib.genAttrs paths (path: "${package}/${path}")
              )).overrideAttrs
                (old: {
                  buildCommand = old.buildCommand + ''
                    for path in ${lib.escapeShellArgs paths}; do
                      [[ -e "$out/$path" ]] || { echo "${package.pname}: selected font path missing: $path" >&2; exit 1; }
                    done
                  '';
                });
          in
          [
            (selectPaths pkgs.geist-font (
              map (name: "share/fonts/truetype/${name}[wght].ttf") [
                "Geist"
                "Geist-Italic"
                "GeistMono"
                "GeistMono-Italic"
              ]
            ))
            (
              {
                "MarkaziText[wght].ttf" = "sha256-QktzMWgRYP8qSyCb/DVuqVZNQpp9rqQ+5Nwo3o/0+f4=";
                "ReemKufi[wght].ttf" = "sha256-M+rRmGzUjBOMTZBsnlpjQYdyaEYfl2I0CaIBTeHNSqQ=";
                "Qahiri-Regular.ttf" = "sha256-nE2M+6e2Y9rX7u61KmJXSfPh9exHKgpjM+FoSi9D298=";
              }
              |> lib.mapAttrs' (
                file: hash:
                lib.nameValuePair "share/fonts/truetype/${file}" (
                  pkgs.fetchurl {
                    name = builtins.replaceStrings [ "[" "]" ] [ "-" "" ] file;
                    url = "https://raw.githubusercontent.com/google/fonts/4662aa00aa3cbe69de11428b65ead922c2ab9683/ofl/${lib.toLower (builtins.head (builtins.match "([[:alpha:]]+).*" file))}/${lib.strings.escapeURL file}";
                    inherit hash;
                  }
                )
              )
              |> pkgs.linkFarm "google-arabic-fonts"
            )
            (selectPaths pkgs.noto-fonts (
              map (name: "share/fonts/noto/${name}.ttf") [
                "NotoNaskhArabic"
                "NotoSansArabic"
              ]
            ))
            pkgs.local.scheherazade-new
            (selectPaths pkgs.nerd-fonts.symbols-only [
              "share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
            ])
          ];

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
        # Each fontconfig build on macOS defaults to its own prefix, never XDG
        home.sessionVariables.FONTCONFIG_FILE = fontsConf;
        home.file.${fontsConf}.source = (pkgs.formats.xml { }).generate "fonts.conf" {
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
            selectfont.rejectfont.glob = "${config.home.homeDirectory}/Library/Fonts/HomeManager/*";
          };
        };
      };
    };
}
