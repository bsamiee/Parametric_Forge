{ lib, ... }:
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
      cask = "cleanshot";
      sparkle = true;
      defaults.analyticsAllowed = false;
    };
    wezterm = {
      id = "com.github.wez.wezterm";
      path = "/Applications/WezTerm.app";
      cask = "wezterm@nightly";
      greedy = true;
      preventSleep = true;
      extensions = [
        "command"
        "tool"
      ];
    };

    # --- [UTILITIES]

    airbuddy = {
      id = "codes.rambo.AirBuddy";
      cask = "airbuddy";
      sparkle = true;
      extraDefaults."Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy" =
        {
          isMultiHostEnabled = false;
          moonOK = false;
        };
    };
    aldente = {
      id = "com.apphousekitchen.aldente-pro";
      cask = "aldente";
      defaults = {
        completelyDisableSleep = 1;
        manualSleepReenableBatteryPercent = 20;
        chargeVal = 80.0;
        displayOffWhenSleepDisabled = true;
        magsafeControl = true;
        dataShareConsent = false;
        receiveBetaUpdates = true;
      };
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
    torBrowser.cask = "tor-browser@alpha";

    # --- [NETWORK]

    tailscale = {
      id = "io.tailscale.ipn.macsys";
      path = "/Applications/Tailscale.app";
      cask = "tailscale-app";
      appBins.tailscale = "Contents/MacOS/Tailscale";
      sparkle = true;
      defaults = {
        TailscaleStartOnLogin = true;
        HideDockIcon = true;
        OnboardingFlow = "hide";
        UnstableUpdatesEnabled = true;
        restartAfterSparkleUpdate = true;
      };
    };

    # --- [COMMUNICATION]

    discord = {
      id = "com.hnc.Discord";
      path = "/Applications/Discord.app";
      cask = "discord";
      jsonPatch = {
        file = "Library/Application Support/discord/settings.json";
        exe = "Discord";
        patch.DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
      };
    };
    microsoftAutoUpdate = {
      id = "com.microsoft.autoupdate2";
      cask = "microsoft-auto-update";
      defaults = {
        ChannelName = "Beta";
        SendAllTelemetryEnabled = false;
      };
    };
    microsoftTeams.cask = "microsoft-teams";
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
    whatsapp.cask = "whatsapp";

    # --- [CLOUD_STORAGE]

    googleDrive = {
      id = "com.google.drivefs";
      path = "/Applications/Google Drive.app";
      cask = "google-drive";
      extraDefaults."Library/Preferences/com.google.drivefs.settings" = {
        ContentCacheMaxKbytes = 2097152;
        MinFreeDiskSpaceKBytes = 10485760;
        DirectConnection = true;
        DisableExternalMediaSync = true;
        DisableOnboardingDialog = true;
      };
      spotlightExclude = [ "Library/Application Support/Google" ];
    };
    onedrive = {
      id = "com.microsoft.OneDrive";
      path = "/Applications/OneDrive.app";
      cask = "onedrive";
      defaults = {
        FilesOnDemandEnabled = true;
        OpenAtLogin = true;
        DisableTutorial = true;
        MinDiskSpaceLimitInMB = 10240;
        EnableODIgnore = [
          "*.tmp"
          "~*"
          ".DS_Store"
          "*.idlk"
          "*.crdownload"
        ];
        EnableODIgnoreFolders = [
          ".git"
          "node_modules"
          "target"
          ".venv"
          "__pycache__"
          ".direnv"
          ".next"
          "dist"
          "build"
          "DerivedData"
        ];
        HydrationDisallowedApps = builtins.toJSON (
          map
            (app: {
              ApplicationId = app;
              MaxBundleVersion = "9999";
              MaxBuildVersion = "9999";
            })
            [
              "rg"
              "fd"
              "jdupes"
              "czkawka_cli"
              "rsync"
              "mdworker_shared"
            ]
        );
      };
      extraDefaults."Library/Preferences/com.microsoft.OneDriveUpdater".Tier = "Insiders";
      spotlightExclude = [ "Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite" ];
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
      preventSleep = true;
    };
    chatgpt = {
      id = "com.openai.codex";
      path = "/Applications/ChatGPT.app";
      cask = "chatgpt";
      preventSleep = true;
    };
    claude = {
      id = "com.anthropic.claudefordesktop";
      path = "/Applications/Claude.app";
      cask = "claude";
      preventSleep = true;
      staticFiles."Library/Application Support/Claude/developer_settings.json" = builtins.toJSON {
        allowDevTools = true;
      };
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
      cask = "calibre";
      extensions = [ "epub" ];
    };
    microsoftExcel = {
      id = "com.microsoft.Excel";
      cask = "microsoft-excel";
      defaults.OfficeWebAddinDeveloperExtras = true;
    };
    microsoftWord = {
      id = "com.microsoft.Word";
      cask = "microsoft-word";
      defaults.OfficeWebAddinDeveloperExtras = true;
    };

    # --- [QUICKLOOK_PLUGINS]

    syntaxHighlight = {
      id = "org.sbarex.SourceCodeSyntaxHighlight";
      cask = "syntax-highlight";
      sparkle = true;
    };
    qlmarkdown = {
      id = "org.sbarex.QLMarkdown";
      cask = "qlmarkdown";
      sparkle = true;
      defaults."qlmarkdown-suppress-editor-warning" = true;
    };
    betterzip = {
      id = "com.macitbetter.betterzip";
      cask = "betterzip";
      sparkle = true;
      extensions = [
        "war"
        "gtar"
        "cab"
      ];
      defaults = {
        MIBDirectExtractByDefault = true;
        MIBShowFinderButton = true;
        MIBShowFinderContextualMenu = true;
        MIBShowAdditionalFinderActions = true;
        MIBDontQuarantineApps = true;
        MIBPostNotifications = true;
        MIBMenubarItem = false;
        updateCheckBeta = true;
        CMCrashReporterIgnoreCrashes = true;
      };
    };
    suspiciousPackage = {
      id = "com.mothersruin.SuspiciousPackageApp";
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
      # Bambu Studio stores the effective slicing mode apart from Developer Mode
      jsonPatch = {
        file = "Library/Application Support/BambuStudio/BambuStudio.conf";
        exe = "BambuStudio";
        path = [ "app" ];
        indent = "--tab";
        patch = {
          developer_mode = true;
          user_mode = "develop";
          enable_webview_devtools = true;
        };
      };
    };
    orcaSlicer = {
      id = "com.orcaslicer.OrcaSlicer";
      path = "/Applications/OrcaSlicer.app";
      cask = "orcaslicer@nightly";
      greedy = true;
      appBins.orca-slicer = "Contents/MacOS/OrcaSlicer";
      jsonPatch = {
        file = "Library/Application Support/OrcaSlicer/OrcaSlicer.conf";
        exe = "OrcaSlicer";
        path = [ "app" ];
        indent = "--tab";
        patch = {
          developer_mode = true;
          show_unsupported_presets = true;
          enable_cad_feature = true;
          mcp_enabled = true;
        };
      };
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
      cask = "linearmouse@beta";
      sparkle = true;
      defaults.betaChannelOn = true;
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

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      inherit (config.local) applications theme typography;
      home = config.home.homeDirectory;
      quicklookMono = typography.roles.mono;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.applications.rhino.bins.rhino-mcp-router =
        "${home}/Library/Application Support/McNeel/Rhinoceros/ai/bin/rhino-mcp-router";
      # Restrict to old log files so general.keystore and telemetryCache.otc* stay intact
      local.redeploy.cleaners.onedrive-logs = {
        tier = "fast";
        command = ''
          dir=${lib.escapeShellArg "${home}/Library/Group Containers/UBF8T346G9.OneDriveStandaloneSuite/FileProviderLogs"}
          [[ -d $dir ]] || exit 0
          fd --hidden --no-ignore --type f -e odlgz -e odlsent --changed-before 14d . "$dir" -X rm -f --
        '';
      };

      # --- [QUICK_LOOK] -----------------------------------------------------------------

      targets.darwin.defaults = {
        ${applications.suspiciousPackage.id} = {
          NSFixedPitchFont = "${lib.replaceStrings [ " " ] [ "" ] quicklookMono}-Regular";
          NSFixedPitchFontSize = 12;
        };
        "${home}/Library/Preferences/${applications.syntaxHighlight.id}" = {
          format = "html";
          "theme-dark" = "!${theme.name}";
          "theme-dark-color" = theme.roles.surface.base.hex;
          "theme-dark-fg-color" = theme.roles.text.primary.hex;
          "font-family" = quicklookMono;
          "font-size" = 15.0;
          "word-wrap" = 2;
          "line-numbers" = true;
          "indent-guides" = true;
          interactive = true;
          about = false;
        };
        pbs.NSServicesStatus."${applications.suspiciousPackage.id} - Open With Suspicious Package - openSelectedPackage" =
          {
            enabled_context_menu = true;
            enabled_services_menu = true;
            presentation_modes = {
              ContextMenu = true;
              ServicesMenu = true;
            };
          };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file."Library/Application Support/Syntax Highlight/Themes/${theme.name}.theme".text =
        let
          inherit (theme) roles;
          inherit (roles) syntax;
          style = c: { Colour = c.hex; };
          comment = style syntax.comment // {
            Italic = true;
          };
        in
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
        };
    };
}
