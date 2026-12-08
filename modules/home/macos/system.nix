{ pythonFor, ... }:
{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) applications theme typography;
      home = config.home.homeDirectory;
      quicklookMono = typography.roles.mono;

      # --- [SPARKLE] --------------------------------------------------------------------

      sparkleAutoUpdate = {
        SUEnableAutomaticChecks = true;
        SUAutomaticallyUpdate = true;
      };

      # --- [PREFERENCE_READERS] ---------------------------------------------------------

      # The `defaults` reads covering the preferences each process loads at launch
      preferenceReaders = {
        Dock = [
          "export com.apple.dock -"
          "read -g AppleSpacesSwitchOnActivate"
        ];
        WindowManager = [ "export com.apple.WindowManager -" ];
        Finder = [
          "export com.apple.finder -"
          "read -g AppleShowAllExtensions"
          "read -g NSTableViewDefaultSizeMode"
        ];
        SystemUIServer = [ "export com.apple.screencapture -" ];
        ControlCenter = [
          "-currentHost export com.apple.controlcenter -"
          "export com.apple.menuextra.clock -"
        ];
        sharingd = [ "export com.apple.sharingd -" ];
      };
      readPreferences =
        reads: "\${ ${lib.concatMapStrings (args: "/usr/bin/defaults ${args} 2>/dev/null || :; ") reads}}";
    in
    {
      targets.darwin.defaults = lib.mkMerge [
        {

          # --- [SCREENSHOTS] ------------------------------------------------------------

          "com.apple.screencapture" = {
            location = config.xdg.userDirs.download;
            disable-shadow = true;
            show-thumbnail = false;
          };

          # --- [MENU_BAR] ---------------------------------------------------------------

          "com.apple.menuextra.clock" = {
            ShowDate = 1;
            ShowDayOfWeek = true;
          };
          "${home}/Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy" =
            {
              isMultiHostEnabled = false;
              moonOK = false;
            };
          "codes.rambo.AirBuddy" = sparkleAutoUpdate;
          "pl.maketheweb.cleanshotx" = sparkleAutoUpdate // {
            analyticsAllowed = false;
          };
          ${applications.tailscale.id} = sparkleAutoUpdate // {
            TailscaleStartOnLogin = true;
            HideDockIcon = true;
            OnboardingFlow = "hide";
            UnstableUpdatesEnabled = true;
            restartAfterSparkleUpdate = true;
          };

          # --- [GLOBAL_DOMAIN] ----------------------------------------------------------

          NSGlobalDomain = {
            AppleShowAllExtensions = true;
            AppleInterfaceStyle = "Dark";
            AppleInterfaceStyleSwitchesAutomatically = false;
            AppleIconAppearanceTheme = "RegularDark";
            AppleICUForce24HourTime = true;
            AppleFontSmoothing = 0;
            NSStatusItemSpacing = 12;
            NSStatusItemSelectionPadding = 6;
            NSTableViewDefaultSizeMode = 1;
            NSNavPanelExpandedStateForSaveMode = true;
            NSNavPanelExpandedStateForSaveMode2 = true;
            NSDocumentSaveNewDocumentsToCloud = false;
            NSAutomaticWindowAnimationsEnabled = false;
            NSUseAnimatedFocusRing = false;
            "com.apple.springing.enabled" = true;
            "com.apple.springing.delay" = 0.25;
            "com.apple.sound.beep.sound" = "/System/Library/Sounds/Tink.aiff";
            WebKitDebugDeveloperExtrasEnabled = true;
            WebKitDeveloperExtras = true;
          };

          # --- [SEARCH_AND_SAFARI] ------------------------------------------------------

          "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
          "com.apple.assistant.support"."Search Queries Data Sharing Status" = 2;
          "com.apple.suggestions".SiriCanLearnFromAppBlacklist = [
            "com.apple.python3"
            applications.messages.id
          ];
          "com.apple.SocialLayer".SharedWithYouEnabled = false;
          "com.apple.Safari" = {
            SuppressSearchSuggestions = true;
            UniversalSearchEnabled = false;
            AllowRemoteAutomation = true;
            IncludeDevelopMenu = true;
          };

          # --- [DEVELOPER_TOOLS] --------------------------------------------------------

          "com.apple.dt.Xcode" = {
            DVTTextEditorTrimTrailingWhitespace = true;
            ShowBuildOperationDuration = true;
            IDEBuildingContinueBuildingAfterErrors = true;
            IDESkipMacroFingerprintValidation = true;
            IDESkipPackagePluginFingerprintValidatation = true;
          };
          "com.apple.CrashReporter" = {
            DialogType = "none";
            UseUNC = true;
          };
          "com.microsoft.Word".OfficeWebAddinDeveloperExtras = true;
          "com.microsoft.Excel".OfficeWebAddinDeveloperExtras = true;
          "com.microsoft.autoupdate2" = {
            ChannelName = "Beta";
            SendAllTelemetryEnabled = false;
          };

          # --- [LAUNCH_SERVICES] --------------------------------------------------------

          "com.apple.LaunchServices".LSQuarantine = false;

          # --- [ARCHIVES_AND_QUICK_LOOK] ------------------------------------------------

          ${applications.betterzip.id} = sparkleAutoUpdate // {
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
          ${applications.suspiciousPackage.id} = {
            NSFixedPitchFont = "${lib.replaceStrings [ " " ] [ "" ] quicklookMono}-Regular";
            NSFixedPitchFontSize = 12;
          };
          "org.sbarex.QLMarkdown" = sparkleAutoUpdate // {
            "qlmarkdown-suppress-editor-warning" = true;
          };
          "org.sbarex.SourceCodeSyntaxHighlight" = sparkleAutoUpdate;
          "${home}/Library/Preferences/org.sbarex.SourceCodeSyntaxHighlight" = {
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

          # --- [POWER] ------------------------------------------------------------------

          "com.apphousekitchen.aldente-pro" = {
            completelyDisableSleep = 1;
            manualSleepReenableBatteryPercent = 20;
            chargeVal = 80.0;
            displayOffWhenSleepDisabled = true;
            magsafeControl = true;
            dataShareConsent = false;
            receiveBetaUpdates = true;
          };

          # --- [INPUT_DEVICES] ----------------------------------------------------------

          "com.lujjjh.LinearMouse" = sparkleAutoUpdate // {
            betaChannelOn = true;
          };

          # --- [SHARING] ----------------------------------------------------------------

          "com.apple.sharingd".DiscoverableMode = "Contacts Only";
        }

        # --- [APP_SLEEP] ----------------------------------------------------------------

        (lib.genAttrs
          (map (name: applications.${name}.id) [
            "wezterm"
            "chatgpt"
            "antigravity"
            "claude"
            "vscode"
          ])
          (_: {
            NSAppSleepDisabled = true;
          })
        )
      ];

      # --- [AIRPLAY_RECEIVER] -----------------------------------------------------------

      targets.darwin.currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;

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

      # --- [DEFAULTS_READERS] -----------------------------------------------------------

      # A process restarts when this activation changed a preference it reads, from a new declaration or a drifted value
      home.activation.snapshotDefaultsReaders = lib.hm.dag.entryBefore [ "setDarwinDefaults" ] ''
        declare -A _defaults_readers=()
        ${lib.concatMapAttrsStringSep "\n" (
          process: reads: "_defaults_readers[${process}]=${readPreferences reads}"
        ) preferenceReaders}
      '';
      home.activation.restartDefaultsReaders = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] ''
        # shellcheck disable=SC2154 # snapshotDefaultsReaders fills _defaults_readers in an earlier entry
        {
        ${lib.concatMapAttrsStringSep "\n" (
          process: reads:
          ''[[ ${readPreferences reads} == "''${_defaults_readers[${process}]}" ]] || run /usr/bin/killall -q ${process} || :''
        ) preferenceReaders}
        }
      '';

      # --- [SCREEN_CAPTURE_APPROVALS] ---------------------------------------------------

      home.activation.screenCaptureApprovals = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe (pythonFor pkgs)} -I ${./screen-capture-approvals.py}
      '';
    };
}
