{ config, lib, ... }:
let

  # --- [PALETTE] ------------------------------------------------------------------------

  name = "dracula";
  polarity = "dark";
  color =
    hex:
    let
      bare = lib.removePrefix "#" hex;
      rgb = map (at: lib.fromHexString (builtins.substring at 2 bare)) [
        0
        2
        4
      ];
    in
    {
      inherit hex bare rgb;
      u32 = lib.fromHexString bare;
      sgr = "38;2;" + lib.concatMapStringsSep ";" toString rgb;
    };
  colors = lib.mapAttrs (_: color);
  palette = colors {
    background = "#15131F";
    surface = "#1F1D2E";
    current_line = "#2A2839";
    selection = "#45425E";
    foreground = "#F8F8F2";
    subtle = "#9EA0BC";
    comment = "#958DC4";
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

  # --- [ANSI] ---------------------------------------------------------------------------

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

  # --- [ROLES] --------------------------------------------------------------------------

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

  # --- [FAMILIES] -----------------------------------------------------------------------

  # Family rows pair a name with its font files or macOS cask; rows with neither ship with the platform
  from =
    package: paths: pkgs:
    map (path: "${package pkgs}/share/fonts/${path}") paths;
  # Apple families license to Apple platforms alone, so macOS takes each from its cask
  apple = name: {
    inherit name;
    cask = "font-" + lib.toLower (lib.replaceStrings [ " " ] [ "-" ] name);
  };
  families = {
    mono = {
      name = "Geist Mono";
      files = from (p: p.geist-font) [
        "truetype/GeistMono[wght].ttf"
        "truetype/GeistMono-Italic[wght].ttf"
      ];
      # OS/2 typo line height per em, the natural height WezTerm's line_height scales
      natural = 1.3;
    };
    sans = {
      name = "Geist";
      files = from (p: p.geist-font) [
        "truetype/Geist[wght].ttf"
        "truetype/Geist-Italic[wght].ttf"
      ];
    };
    system = apple "SF Pro";
    symbols = {
      name = "Symbols Nerd Font Mono";
      files = from (p: p.nerd-fonts.symbols-only) [
        "truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
      ];
    };
    scripts = {
      naskh = [
        {
          name = "Scheherazade New";
          files = from (p: p.scheherazade-new) [ "truetype" ];
        }
        {
          name = "Noto Naskh Arabic";
          files = from (p: p.noto-fonts) [ "noto/NotoNaskhArabic.ttf" ];
        }
      ];
      sans = [
        {
          name = "Noto Sans Arabic";
          files = from (p: p.noto-fonts) [ "noto/NotoSansArabic.ttf" ];
        }
      ];
    };
    # Library families serve documents and design work, never a fallback chain
    library =
      map apple [
        "New York"
        "SF Arabic"
        "SF Compact"
        "SF Mono"
      ]
      ++
        lib.mapAttrsToList
          (name: file: {
            inherit name;
            files = from (p: p.local.google-fonts-arabic) [ "truetype/${file}.ttf" ];
          })
          {
            "Markazi Text" = "MarkaziText[wght]";
            Qahiri = "Qahiri-Regular";
            "Reem Kufi" = "ReemKufi[wght]";
          };
    emoji.name = "Apple Color Emoji";
    # System families cover the arrow, math, technical, shape, braille, and dingbat blocks the families above lack
    gaps =
      map (name: { inherit name; }) [
        "Apple Symbols"
        "STIX Two Math"
        "Zapf Dingbats"
      ]
      ++ [ families.system ];
  };
  nameOf =
    value:
    {
      list = map nameOf value;
      set = value.name or (lib.mapAttrs (_: nameOf) value);
    }
    .${builtins.typeOf value};
  chain = [
    families.mono
    families.symbols
  ]
  ++ families.scripts.naskh
  ++ [ families.emoji ]
  ++ families.gaps;
  rows =
    value:
    {
      list = lib.concatMap rows value;
      set =
        {
          true = [ value ];
          false = lib.concatMap rows (lib.attrValues value);
        }
        .${lib.boolToString (value ? name)};
    }
    .${builtins.typeOf value};
  members = rows (removeAttrs families [ "gaps" ]);
  shipped = lib.filter (family: family ? files);

  # --- [FONTS] --------------------------------------------------------------------------

  fonts = rec {
    roles = nameOf families;
    chains = {
      mono = nameOf chain;
      # Families the font package carries to every platform, for hosts without the Apple system set
      portable = nameOf (shipped chain);
    };
    # Leading scales the natural line height (WezTerm); lineHeight scales the em (CSS, Windows Terminal)
    surfaces.terminal = rec {
      size = 13.0;
      leading = 0.95;
      lineHeight = leading * families.mono.natural;
    };
    defaultFonts = {
      monospace = chains.mono;
      sansSerif = [ roles.sans ] ++ roles.scripts.sans;
      serif = roles.scripts.naskh;
      emoji = [ roles.emoji ];
    };
    # One derivation of every shipped font file, plus the Windows registry name of each file
    package =
      pkgs:
      pkgs.runCommandLocal "theme-fonts"
        {
          nativeBuildInputs = [
            pkgs.fontconfig
            pkgs.jq
          ];
        }
        ''
          mkdir -p $out/share/fonts/truetype $out/share/windows
          find -L ${
            lib.escapeShellArgs (lib.concatMap (family: family.files pkgs) (shipped members))
          } -type f -name '*.[ot]tf' -exec cp -t $out/share/fonts/truetype {} +
          fc-scan --format '%{index}\t%{file}\t%{fullname[0]}\t%{fontformat}\n' $out/share/fonts/truetype \
            | jq -Rn '[inputs | split("\t") | select(.[0] == "0" and .[2] != "")
                | {(.[1] | split("/") | last): "\(.[2]) (\({CFF: "OpenType"}[.[3]] // "TrueType"))"}] | add' \
            > $out/share/windows/fonts.json
        '';
  };

  theme = {
    inherit
      name
      polarity
      palette
      ansi
      roles
      fonts
      ;
    hexOf = lib.mapAttrs (_: c: c.hex);
    bareOf = lib.mapAttrs (_: c: c.bare);
    u32Of = lib.mapAttrs (_: c: c.u32);
  };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.theme = lib.mkOption {
    readOnly = true;
    type = lib.types.raw;
    default = theme;
  };

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications = lib.listToAttrs (
    map (family: lib.nameValuePair (lib.strings.toCamelCase family.cask) { inherit (family) cask; }) (
      lib.filter (family: family ? cask) members
    )
  );

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [DARWIN]

    darwin.base =
      { pkgs, ... }:
      {
        fonts.packages = [ (fonts.package pkgs) ];
      };

    # --- [NIXOS]

    nixos.base.console.colors = map (c: c.bare) (ansi.normal ++ ansi.bright);

    # Linux desktops use shipped portable families plus native Linux fallbacks in place of Apple system fonts
    nixos.role-workstation =
      { pkgs, ... }:
      {
        fonts = {
          packages = [ (fonts.package pkgs) ];
          enableDefaultPackages = true;
          fontconfig.defaultFonts = removeAttrs fonts.defaultFonts [ "emoji" ] // {
            monospace = fonts.chains.portable ++ [
              "DejaVu Sans Mono"
              "Noto Color Emoji"
            ];
          };
        };
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      { lib, ... }:
      {
        options.local.theme = lib.mkOption {
          readOnly = true;
          type = lib.types.raw;
          default = config.local.theme;
        };

        config.home.sessionVariables = {
          # Foreground and background ANSI indexes, read by DuckDB, Vim, and other polarity probes
          COLORFGBG =
            {
              dark = "15;0";
              light = "0;15";
            }
            .${polarity};
          LS_COLORS =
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
      };

    homeManager.darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      {

        # --- [FONTCONFIG]

        fonts.fontconfig = {
          enable = true;
          inherit (fonts) defaultFonts;
        };
        # Each fontconfig build on macOS defaults to its own prefix, never XDG
        home.sessionVariables.FONTCONFIG_FILE = "${config.xdg.configHome}/fontconfig/fonts.conf";

        # --- [CONFIG_FILES]

        home.file."Library/Fonts/.home-manager-fonts-version".enable = lib.mkForce false;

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
          };
        };
      };
  };
}
