{
  config,
  lib,
  site,
  ...
}:
let
  data = lib.importJSON ./theme.json;
  inherit (data) name polarity;

  # --- [PALETTE] ------------------------------------------------------------------------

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
  palette = lib.mapAttrs (_: color) data.palette;
  resolve = value: palette.${value} or (color value);
  ansi = lib.mapAttrs (
    _: slots:
    map (slot: resolve slots.${slot}) [
      "black"
      "red"
      "green"
      "yellow"
      "blue"
      "magenta"
      "cyan"
      "white"
    ]
  ) data.ansi;
  roles = lib.mapAttrs (
    _:
    lib.mapAttrs (
      _: value:
      {
        string = resolve value;
        set = value // {
          color = resolve value.color;
        };
      }
      .${builtins.typeOf value}
    )
  ) data.roles;

  # --- [TEMPLATES] ----------------------------------------------------------------------

  tokens = {
    "@theme@" = name;
    "@domain@" = site.network.domain;
    "@workspace@" = site.workspace.directory;
  }
  // lib.concatMapAttrs (
    group:
    lib.mapAttrs' (role: value: lib.nameValuePair "@${group}.${role}@" (value.color or value).hex)
  ) roles;
  render =
    path:
    fromTOML (lib.replaceStrings (lib.attrNames tokens) (lib.attrValues tokens) (lib.readFile path));

  # --- [FAMILIES] -----------------------------------------------------------------------

  from =
    package: paths: pkgs:
    map (path: "${package pkgs}/share/fonts/${path}") paths;
  apple = name: {
    inherit name;
    cask = "font-" + lib.toLower (lib.replaceStrings [ " " ] [ "-" ] name);
  };
  families = {
    mono = {
      inherit (data.fonts.chain.mono) name natural;
      files = from (p: p.geist-font) [
        "truetype/GeistMono[wght].ttf"
        "truetype/GeistMono-Italic[wght].ttf"
      ];
    };
    sans = {
      inherit (data.fonts.text.sans) name;
      files = from (p: p.geist-font) [
        "truetype/Geist[wght].ttf"
        "truetype/Geist-Italic[wght].ttf"
      ];
    };
    system = apple "SF Pro";
    symbols = {
      inherit (data.fonts.chain.symbols) name;
      files = from (p: p.nerd-fonts.symbols-only) [
        "truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
      ];
    };
    scripts = {
      naskh = [
        {
          inherit (data.fonts.chain.scheherazade) name;
          files = from (p: p.scheherazade-new) [ "truetype" ];
        }
        {
          inherit (data.fonts.chain.naskh) name;
          files = from (p: p.noto-fonts) [ "noto/NotoNaskhArabic.ttf" ];
        }
      ];
      sans = [
        {
          inherit (data.fonts.text.arabic) name;
          files = from (p: p.noto-fonts) [ "noto/NotoSansArabic.ttf" ];
        }
      ];
    };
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
    };
    surfaces.terminal = data.fonts.terminal // {
      lineHeight = data.fonts.terminal.leading * families.mono.natural;
    };
    defaultFonts = {
      monospace = chains.mono;
      sansSerif = [ roles.sans ] ++ roles.scripts.sans;
      serif = roles.scripts.naskh;
      emoji = [ roles.emoji ];
    };
    package =
      pkgs:
      pkgs.runCommandLocal "theme-fonts" { } ''
        mkdir -p $out/share/fonts/truetype
        find -L ${
          lib.escapeShellArgs (lib.concatMap (family: family.files pkgs) (shipped members))
        } -type f -name '*.[ot]tf' -exec cp -t $out/share/fonts/truetype {} +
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
      render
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
        home.sessionVariables.FONTCONFIG_FILE = "${config.xdg.configHome}/fontconfig/fonts.conf";

        # --- [CONFIG_FILES]

        home.file."Library/Fonts/.home-manager-fonts-version".enable = lib.mkForce false;

        xdg.configFile."fontconfig/fonts.conf".source = pkgs.makeFontsConf {
          fontDirectories = [ ];
          includes = [ "${pkgs.fontconfig.out}/etc/fonts/conf.d" ];
        };
      };
  };
}
