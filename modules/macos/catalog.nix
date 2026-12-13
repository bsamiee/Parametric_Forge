{ lib, ... }:
let
  onedriveStandalone = {
    id = "com.microsoft.OneDrive";
    dataDir = "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite";
  };
in
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications = {

    # --- [CORE_APPS]

    onePassword = {
      id = "com.1password.1password";
      path = "/Applications/1Password.app";
      cask = "1password@nightly";
    };
    cleanshot = {
      id = "pl.maketheweb.cleanshotx";
      path = "/Applications/CleanShot X.app";
      cask = "cleanshot";
    };
    wezterm = {
      id = "com.github.wez.wezterm";
      path = "/Applications/WezTerm.app";
      cask = "wezterm@nightly";
      greedy = true;
      extensions = [
        "command"
        "tool"
      ];
    };

    # --- [UTILITIES]

    airbuddy = {
      id = "codes.rambo.AirBuddy";
      path = "/Applications/AirBuddy.app";
      cask = "airbuddy";
    };
    aldente = {
      id = "com.apphousekitchen.aldente-pro";
      path = "/Applications/AlDente.app";
      cask = "aldente";
    };
    raycast = {
      id = "com.raycast.macos";
      path = "/Applications/Raycast.app";
      cask = "raycast";
    };

    # --- [BROWSERS]

    arc = {
      id = "company.thebrowser.Browser";
      path = "/Applications/Arc.app";
      spotlightExclude = [ "Library/Application Support/Arc/User Data" ];
    };
    chrome = {
      id = "com.google.Chrome";
      path = "/Applications/Google Chrome.app";
      cask = "google-chrome";
      schemes = [ "http" ];
      spotlightExclude = [ "Library/Application Support/Google" ];
    };
    torBrowser = {
      id = "org.torproject.torbrowseralpha";
      path = "/Applications/Tor Browser Alpha.app";
      cask = "tor-browser@alpha";
    };

    # --- [NETWORK]

    tailscale = {
      id = "io.tailscale.ipn.macsys";
      path = "/Applications/Tailscale.app";
      cask = "tailscale-app";
      appBins.tailscale = "Contents/MacOS/Tailscale";
    };

    # --- [COMMUNICATION]

    discord = {
      id = "com.hnc.Discord";
      path = "/Applications/Discord.app";
      cask = "discord";
    };
    microsoftAutoUpdate = {
      id = "com.microsoft.autoupdate2";
      path = "/Library/Application Support/Microsoft/MAU2.0/Microsoft AutoUpdate.app";
      cask = "microsoft-auto-update";
      defaults = {
        ChannelName = "Beta";
        SendAllTelemetryEnabled = false;
      };
    };
    microsoftTeams = {
      id = "com.microsoft.teams2";
      path = "/Applications/Microsoft Teams.app";
      cask = "microsoft-teams";
    };
    superhuman = {
      id = "com.superhuman.electron";
      path = "/Applications/Superhuman.app";
      cask = "superhuman";
      schemes = [ "mailto" ];
      spotlightExclude = [
        "Library/Application Support/Superhuman/Cache"
        "Library/Application Support/Superhuman/Code Cache"
        "Library/Application Support/Superhuman/Service Worker"
      ];
    };
    whatsapp = {
      id = "net.whatsapp.WhatsApp";
      path = "/Applications/WhatsApp.app";
      cask = "whatsapp";
    };

    # --- [CLOUD_STORAGE]

    googleDrive = {
      id = "com.google.drivefs";
      path = "/Applications/Google Drive.app";
      cask = "google-drive";
      spotlightExclude = [ "Library/Application Support/Google" ];
    };
    onedrive = {
      inherit (onedriveStandalone) id;
      path = "/Applications/OneDrive.app";
      cask = "onedrive";
      spotlightExclude = [ onedriveStandalone.dataDir ];
    };
    # Tuned hybrid MEGA: keep ~/MEGA Spotlight-indexed for Raycast while excluding caches
    megasync = {
      id = "mega.mac";
      path = "/Applications/MEGAsync.app";
      cask = "megasync";
      spotlightExclude = [ "Library/Application Support/Mega Limited" ];
    };
    megacmd = {
      id = "megacmd.mac";
      path = "/Applications/MEGAcmd.app";
      cask = "megacmd-app";
      appBins = lib.genAttrs [
        "mega-configure"
        "mega-proxy"
        "mega-sync-config"
        "mega-sync-ignore"
        "mega-sync-issues"
      ] (bin: "Contents/MacOS/${bin}");
      spotlightExclude = [ ".megaCmd" ];
    };

    # --- [DEVELOPMENT]

    antigravity = {
      id = "com.google.antigravity";
      path = "/Applications/Antigravity.app";
      cask = "antigravity";
    };
    chatgpt = {
      id = "com.openai.codex";
      path = "/Applications/ChatGPT.app";
      cask = "chatgpt";
    };
    claude = {
      id = "com.anthropic.claudefordesktop";
      path = "/Applications/Claude.app";
      cask = "claude";
    };
    developer.mas = {
      name = "Developer";
      id = 640199958;
    };
    drafts = {
      id = "com.agiletortoise.Drafts-OSX";
      path = "/Applications/Drafts.app";
      mas = {
        name = "Drafts";
        id = 1435957248;
      };
    };
    rasad = {
      id = "app.rasm.rasad";
      path = "/Applications/Rasad.app";
      appBins.rasad = "Contents/Helpers/server";
    };
    sfSymbols = {
      id = "com.apple.SFSymbols-beta";
      path = "/Applications/SF Symbols Beta.app";
      cask = "sf-symbols@beta";
      localCask = true;
      greedy = true;
    };

    # --- [MEDIA]

    # Canvas preferences belong to Figma. Its macOS plist only configures administration settings.
    figma = {
      id = "com.figma.Desktop";
      path = "/Applications/Figma.app";
      cask = "figma";
    };
    mpv = {
      id = "io.mpv";
      copyApp = "mpv.app";
      extensions = [
        "mp3"
        "m4a"
        "aac"
        "wav"
        "aiff"
        "aif"
        "caf"
        "ogg"
        "opus"
        "mid"
        "midi"
        "mp4"
        "m4v"
        "mov"
        "avi"
        "wmv"
        "mpg"
        "mpeg"
        "mts"
        "m2ts"
        "webm"
      ];
    };
    spotify = {
      id = "com.spotify.client";
      path = "/Applications/Spotify.app";
      cask = "spotify";
      appBins = {
        spotify_cli = "Contents/MacOS/spotify_cli";
        save-to-spotify = "Contents/MacOS/save-to-spotify";
      };
      spotlightExclude = [ "Library/Application Support/Spotify/PersistentCache" ];
    };
    vmrv2 = {
      id = "com.vmrv2.vmrv2";
      path = "/Applications/vmrv2.app";
      cask = "vmrv2";
      localCask = true;
    };
    voicebox = {
      id = "sh.voicebox.app";
      path = "/Applications/Voicebox.app";
      cask = "voicebox";
      localCask = true;
    };

    # --- [DOCUMENTS]

    calibre = {
      id = "net.kovidgoyal.calibre";
      path = "/Applications/calibre.app";
      cask = "calibre";
      extensions = [ "epub" ];
    };
    microsoftExcel = {
      id = "com.microsoft.Excel";
      path = "/Applications/Microsoft Excel.app";
      cask = "microsoft-excel";
    };
    microsoftWord = {
      id = "com.microsoft.Word";
      path = "/Applications/Microsoft Word.app";
      cask = "microsoft-word";
    };

    # --- [QUICKLOOK_PLUGINS]

    syntaxHighlight = {
      id = "org.sbarex.SourceCodeSyntaxHighlight";
      path = "/Applications/Syntax Highlight.app";
      cask = "syntax-highlight";
    };
    qlmarkdown = {
      id = "org.sbarex.QLMarkdown";
      path = "/Applications/QLMarkdown.app";
      cask = "qlmarkdown";
    };
    betterzip = {
      id = "com.macitbetter.betterzip";
      path = "/Applications/BetterZip.app";
      cask = "betterzip";
      extensions = [
        "war"
        "gtar"
        "cab"
      ];
    };
    suspiciousPackage = {
      id = "com.mothersruin.SuspiciousPackageApp";
      path = "/Applications/Suspicious Package.app";
      cask = "suspicious-package";
    };

    # --- [FONTS]

    fontNewYork.cask = "font-new-york";
    fontSfArabic.cask = "font-sf-arabic";
    fontSfCompact.cask = "font-sf-compact";
    fontSfMono.cask = "font-sf-mono";
    fontSfPro.cask = "font-sf-pro";
    typeface = {
      id = "com.criminalbird.typeface.beta";
      extensions = [
        "otf"
        "ttf"
        "ttc"
        "otc"
        "woff"
        "woff2"
        "dfont"
        "typeface-license"
        "typeface-backup"
      ];
    };

    # --- [GRAPHICS_AND_CAD]

    inkscape = {
      id = "org.inkscape.Inkscape";
      path = "/Applications/Inkscape.app";
      cask = "inkscape";
    };
    rhino = {
      id = "com.mcneel.rhinoceros.9";
      extensions = [
        "stl"
        "dwg"
        "dxf"
        "obj"
        "fbx"
        "ply"
        "step"
        "stp"
        "iges"
        "igs"
        "skp"
        "3ds"
        "wrl"
        "3mf"
        "dgn"
      ];
      spotlightExclude = [ "Library/Application Support/McNeel" ];
    };

    # --- [3D_PRINTING]

    bambuStudio = {
      id = "com.bambulab.bambu-studio";
      path = "/Applications/BambuStudio.app";
      cask = "bambu-studio@beta";
      appBins.bambu-studio = "Contents/MacOS/BambuStudio";
    };
    orcaSlicer = {
      id = "com.orcaslicer.OrcaSlicer";
      path = "/Applications/OrcaSlicer.app";
      cask = "orcaslicer@nightly";
      greedy = true;
      appBins.orca-slicer = "Contents/MacOS/OrcaSlicer";
    };

    # --- [INPUT_DEVICES]

    karabiner = {
      id = "org.pqrs.Karabiner-Elements.Settings";
      path = "/Applications/Karabiner-Elements.app";
      cask = "karabiner-elements@beta";
      localCask = true;
      greedy = true;
    };
    linearMouse = {
      id = "com.lujjjh.LinearMouse";
      path = "/Applications/LinearMouse.app";
      cask = "linearmouse@beta";
    };

    # --- [APPLE_BUILTINS]

    colorsync = {
      id = "com.apple.ColorSyncUtility";
      extensions = [
        "icc"
        "icm"
      ];
    };
    finder = {
      id = "com.apple.finder";
      schemes = [ "ftp" ];
    };
    messages = {
      id = "com.apple.MobileSMS";
      path = "/System/Applications/Messages.app";
    };
    preview = {
      id = "com.apple.Preview";
      extensions = [
        "jpg"
        "jpeg"
        "png"
        "gif"
        "webp"
        "heic"
        "heif"
        "avif"
        "jxl"
      ];
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules = {

    # --- [DARWIN]

    darwin.base = { config, lib, ... }: {
      system.defaults.CustomSystemPreferences =
        let
          onedrive = config.local.site.applications.onedrive or null;
        in
        lib.optionalAttrs
          (onedrive != null && onedrive.cask != null && onedrive.id == onedriveStandalone.id)
          {
            # Standalone OneDrive uses machine preferences for its free-space floor.
            "/Library/Preferences/${onedrive.id}".MinDiskSpaceLimitInMB = 10240;
          };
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
        inherit (config.local) theme;
        home = config.home.homeDirectory;
      in
      {

        # --- [DEFINITIONS] ----------------------------------------------------------------

        local.applications.rhino.bins.rhino-mcp-router =
          "${home}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";
        # Restrict to old log files so general.keystore and telemetryCache.otc* stay intact
        local.redeploy.cleaners.onedrive-logs =
          lib.mkIf ((config.local.applications.onedrive.id or null) == onedriveStandalone.id)
            {
              tier = "fast";
              command = ''
                dir=${lib.escapeShellArg "${home}/${onedriveStandalone.dataDir}/FileProviderLogs"}
                [[ -d $dir ]] || exit 0
                fd --hidden --no-ignore --type f -e odlgz -e odlsent --changed-before 14d . "$dir" -X rm -f --
              '';
            };

        # --- [ACTIVATION] -----------------------------------------------------------------

        home.activation.seedEditableAppFiles =
          let
            inherit (theme) roles;
            inherit (roles) syntax;
            style = c: { Colour = c.hex; };
            comment = style syntax.comment // {
              Italic = true;
            };
            themeFile = pkgs.writeText "${theme.name}.theme" (
              lib.generators.toLua { asBindings = true; } {
                Description = lib.strings.toSentenceCase theme.name;
                Categories = [ "dark" ];
                Canvas = style roles.surface.base;
                Default = style roles.text.primary;
                LineNum = style roles.text.subtle;
                Number = style syntax.number;
                String = style syntax.string;
                Escape = style syntax.escape;
                StringPreProc = style syntax.escape;
                Interpolation = style syntax.variable;
                Operator = style syntax.operator;
                PreProcessor = style syntax.keyword;
                BlockComment = comment;
                LineComment = comment;
                # highlight's language files keep keywords in group 1, types in group 2, and function calls in group 4
                Keywords = map style [
                  syntax.keyword
                  syntax.type
                  syntax.constant
                  syntax.function
                  syntax.variable
                  syntax.attribute
                ];
              }
            );
            files = {
              "Library/Application Support/Claude/developer_settings.json" = null;
              "Library/Application Support/Syntax Highlight/Themes/${theme.name}.theme" = themeFile;
            };
          in
          lib.hm.dag.entryBetween [ "linkGeneration" ] [ "writeBoundary" ] ''
            (
              [[ -v DRY_RUN ]] && exit 0

              editable_app_file() {
                local path=${lib.escapeShellArg home}/$1 next="$newGenPath/home-files/$1"
                local source=''${2-} previous=
                [[ ! -e $next && ! -L $next ]] || return 0
                if [[ -v oldGenPath && -L $path ]]; then
                  # Preserve the old generation's content before Home Manager retires its link.
                  previous="''${ /usr/bin/readlink -f "$oldGenPath/home-files"; }/$1"
                  [[ ''${ /usr/bin/readlink "$path"; } == "$previous" ]] || return 0
                  source=$previous
                elif [[ -v oldGenPath || -z $source || -e $path || -L $path ]]; then
                  return 0
                fi
                (
                  [[ -d ''${path%/*} ]] || /bin/mkdir -p "''${path%/*}"
                  copy=''${ /usr/bin/mktemp "$path.XXXXXX"; }
                  trap '/bin/rm -f "$copy"' EXIT
                  /usr/bin/install -m 0600 "$source" "$copy"
                  if [[ -z $previous ]]; then
                    ${lib.getExe' pkgs.coreutils "ln"} -T -- "$copy" "$path" || [[ -e $path || -L $path ]]
                  elif [[ -L $path && ''${ /usr/bin/readlink "$path"; } == "$previous" ]]; then
                    /bin/mv -fh "$copy" "$path"
                  fi
                )
              }
              ${lib.concatMapAttrsStringSep "\n" (
                path: source:
                "editable_app_file ${lib.escapeShellArg path}"
                + lib.optionalString (source != null) " ${lib.escapeShellArg (toString source)}"
              ) files}
            )
          '';
      };
  };
}
