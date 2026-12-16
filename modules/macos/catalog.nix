{ lib, siteOptions, ... }:
let
  onedriveData = "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite";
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
      # System policy keys the app reads from user defaults, https://tailscale.com/kb/1315/mdm-keys
      defaults = {
        TailscaleStartOnLogin = true;
        HideDockIcon = true;
        OnboardingFlow = "hide";
        AppIntroShown = true;
        IPAddressCopiedAlertSuppressed = true;
        SUEnableAutomaticChecks = true;
        SUAutomaticallyUpdate = true;
        UnstableUpdates = "always";
      };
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
      id = "com.microsoft.OneDrive";
      path = "/Applications/OneDrive.app";
      cask = "onedrive";
      spotlightExclude = [ onedriveData ];
    };
    # MEGAsync materializes ~/MEGA, which stays Spotlight-indexed for Raycast while its caches do not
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
    atelier = {
      id = "app.rasm.atelier";
      path = "/Applications/Atelier.app";
    };
    rasad = {
      id = "app.rasm.rasad";
      path = "/Applications/Rasad.app";
      appBins.rasad = "Contents/Helpers/server";
    };
    relay = {
      id = "app.rasm.relay";
      path = "/Applications/Relay.app";
    };
    sfSymbols = {
      id = "com.apple.SFSymbols-beta";
      path = "/Applications/SF Symbols Beta.app";
      cask = "sf-symbols@beta";
    };
    t3Code = {
      id = "com.t3tools.t3code";
      path = "/Applications/T3 Code (Nightly).app";
      cask = "t3-code@nightly";
    };

    # --- [MEDIA]

    # Figma owns canvas preferences, its macOS plist holds administration settings alone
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
    };
    voicebox = {
      id = "sh.voicebox.app";
      path = "/Applications/Voicebox.app";
      cask = "voicebox";
    };

    # --- [DOCUMENTS]

    calibre = {
      id = "net.kovidgoyal.calibre";
      path = "/Applications/calibre.app";
      cask = "calibre";
      extensions = [ "epub" ];
    };
    libreoffice = {
      id = "org.libreoffice.script";
      path = "/Applications/LibreOffice.app";
      cask = "libreoffice";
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

    typeface = {
      id = "com.criminalbird.typeface.beta";
      path = "/Applications/Typeface-beta.app";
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
      path = "/Applications/Rhino 9.app";
      cask = "rhino@daily";
      defaults.NSAppSleepDisabled = true;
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
      greedy = true;
    };
    logiOptions = {
      id = "com.logi.optionsplus";
      path = "/Applications/logioptionsplus.app";
      cask = "logi-options+";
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

    # Standalone OneDrive reads its free-space floor from machine preferences
    darwin.base =
      { config, ... }:
      {
        imports = [ siteOptions ];
        system.defaults.CustomSystemPreferences."/Library/Preferences/${config.local.site.applications.onedrive.id}".MinDiskSpaceLimitInMB =
          10240;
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
        inherit (pkgs.local) hops;
        home = config.home.homeDirectory;
        hopsDirectory = "${home}/Library/Application Support/McNeel/Rhinoceros/packages/9.0/Hops";
      in
      {

        # --- [DEFINITIONS]

        local.applications.rhino.bins.rhino-mcp-router =
          "${home}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";

        # --- [RHINO]

        # Each fix replaces only the exact Mac binary the active Yak installed, and reruns when Yak or the fix changes
        local.activationStamps.hops.paths = [
          "${hopsDirectory}/manifest.txt"
          "${hopsDirectory}/${hops.version}/rhino.compute/rhino.compute.dll"
          "${hopsDirectory}/${hops.version}/Hops.gha"
        ];
        home.activation.hops =
          let
            replace = path: binary: symbols: ''
              if ${lib.getExe' pkgs.diffutils "cmp"} -s "${hops}/stock/${binary}" "$hopsVersion/${path}${binary}"; then
                run install -m644 ${hops}/${symbols} ${hops}/${binary} "$hopsVersion/${path}"
              fi
            '';
          in
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            hopsPackage=${lib.escapeShellArg hopsDirectory}
            hopsVersion="$hopsPackage/${hops.version}"
            if [[ -f "$hopsPackage/manifest.txt" && $(<"$hopsPackage/manifest.txt") == ${lib.escapeShellArg hops.version} ]]; then
              ${replace "rhino.compute/" "rhino.compute.dll" "rhino.compute.pdb"}
              ${replace "" "Hops.gha" "Hops.gha.pdb"}
            fi
          '';

        # --- [ONEDRIVE]

        # OneDrive log cleanup matches old log files alone, so general.keystore and telemetryCache.otc* stay intact
        local.redeploy.cleaners.onedrive-logs.reap."\\.(odlgz|odlsent)$" = {
          age = "14d";
          dirs = [ "${home}/${onedriveData}/FileProviderLogs" ];
        };

        # --- [CONFIG_FILES]

        # Syntax Highlight edits its themes in place, so the theme seeds once
        local.initialFiles.syntaxHighlightTheme =
          let
            inherit (theme) roles;
            inherit (roles) syntax;
            style = c: { Colour = c.hex; };
            comment = style syntax.comment // {
              Italic = true;
            };
          in
          {
            target = "${home}/Library/Application Support/Syntax Highlight/Themes/${theme.name}.theme";
            source = pkgs.writeText "${theme.name}.theme" (
              lib.generators.toLua { asBindings = true; } {
                Description = lib.strings.toSentenceCase theme.name;
                Categories = [ theme.polarity ];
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
          };
      };
  };
}
