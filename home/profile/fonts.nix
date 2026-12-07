{
  config,
  lib,
  pkgs,
  ...
}:
let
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
      package = selectPaths pkgs.local.nerd-fonts-symbols-only [
        "share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
      ];
      inherit statusAlphabet;
    };
    "Scheherazade New".package = pkgs.local.scheherazade-new;
    "Noto Naskh Arabic".package = notoArabic;
    "Noto Sans Arabic".package = notoArabic;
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
    emoji = "Apple Color Emoji";
    # macOS fonts close arrow, math, technical, shape, braille, and dingbat blocks earlier families lack, and SF Pro closes SF Symbols private-use code points CoreText fallback skips.
    gaps = [
      "Apple Symbols"
      "STIX Two Math"
      "Zapf Dingbats"
      "SF Pro"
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

  config = {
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
    xdg.configFile."fontconfig/fonts.conf".source = (pkgs.formats.xml { }).generate "fonts.conf" {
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
}
