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
  statusAlphabet = [
    [
      "running"
      "ea71"
      "[>]"
    ]
    [
      "idle"
      "eabc"
      "[ ]"
    ]
    [
      "attention"
      "eb32"
      "[?]"
    ]
    [
      "failure"
      "ea87"
      "[X]"
    ]
    [
      "ok"
      "eab2"
      "[OK]"
    ]
    [
      "bell"
      "eaa2"
      "[B]"
    ]
    [
      "warning"
      "ea6c"
      "[!]"
    ]
    [
      "sync"
      "ea77"
      "[~]"
    ]
  ];
  catalog = {
    "Geist Mono" = {
      package = geist;
      lineHeight = 0.95;
    };
    Geist.package = geist;
    "Symbols Nerd Font Mono" = {
      package = selectPaths pkgs.nerd-fonts-symbols-only-current [
        "share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
      ];
      inherit statusAlphabet;
    };
    "Scheherazade New".package = pkgs.scheherazade-new-current;
    "Noto Naskh Arabic".package = notoArabic;
    "Noto Sans Arabic".package = notoArabic;
  };

  # --- [ROLES_CHAINS_SURFACES]
  roles = {
    mono = "Geist Mono";
    sans = "Geist";
    symbols = "Symbols Nerd Font Mono";
    scripts = [
      "Scheherazade New"
      "Noto Naskh Arabic"
      "Noto Sans Arabic"
    ];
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
  ++ roles.scripts
  ++ [ roles.emoji ]
  ++ roles.gaps;

  mkSurface = family: size: leading: { inherit family size leading; };
  surfaces.quicklook = mkSurface "mono" 15.0 1.5;
  surfaces.terminal = mkSurface "mono" 13.0 catalog.${roles.mono}.lineHeight;
in
{
  config = {
    _module.args.typography = {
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

    home.packages = lib.unique (lib.mapAttrsToList (_: row: row.package) catalog);

    # --- [FONTCONFIG]
    fonts.fontconfig = {
      enable = true;
      defaultFonts = {
        monospace = chains.mono;
        sansSerif = [ roles.sans ] ++ roles.scripts;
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
