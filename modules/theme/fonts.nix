{ lib, ... }:
let

  # --- [ROLES] --------------------------------------------------------------------------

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

  # --- [SURFACES] -----------------------------------------------------------------------

  surfaces.terminal = {
    size = 13.0;
    leading = 0.95;
  };
  typography = {
    inherit roles chains surfaces;
  };

  # --- [PACKAGES] -----------------------------------------------------------------------

  fontPackages =
    pkgs:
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
      pkgs.local.google-fonts-arabic
      (selectPaths pkgs.noto-fonts (
        map (name: "share/fonts/noto/${name}.ttf") [
          "NotoNaskhArabic"
          "NotoSansArabic"
        ]
      ))
      pkgs.scheherazade-new
      (selectPaths pkgs.nerd-fonts.symbols-only [
        "share/fonts/truetype/NerdFonts/Symbols/SymbolsNerdFontMono-Regular.ttf"
      ])
    ];
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.typography = lib.mkOption {
    readOnly = true;
    type = lib.types.raw;
    default = typography;
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [DARWIN]

    darwin.base =
      { pkgs, ... }:
      {

        # --- [FONTS]

        fonts.packages = fontPackages pkgs;
      };

    # --- [HOME_MANAGER]

    homeManager.darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        flakeTypography = config.local.typography;
      in
      {

        # --- [OPTIONS]

        options.local.typography = lib.mkOption {
          readOnly = true;
          type = lib.types.raw;
          default = typography;
        };

        # --- [FONTCONFIG]

        config.fonts.fontconfig = {
          enable = true;
          defaultFonts = {
            monospace = flakeTypography.chains.mono;
            sansSerif = [ flakeTypography.roles.sans ] ++ flakeTypography.roles.scripts.sans;
            serif = flakeTypography.roles.scripts.naskh;
            emoji = [ flakeTypography.roles.emoji ];
          };
        };
        # Each fontconfig build on macOS defaults to its own prefix, never XDG
        config.home.sessionVariables.FONTCONFIG_FILE = "${config.xdg.configHome}/fontconfig/fonts.conf";

        # --- [CONFIG_FILES]

        config.home.file."Library/Fonts/.home-manager-fonts-version".enable = lib.mkForce false;

        config.xdg.configFile."fontconfig/fonts.conf".source =
          (pkgs.formats.xml { }).generate "fonts.conf"
            {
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
