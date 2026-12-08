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
      inherit (config.targets.darwin) defaults currentHostDefaults;
      home = config.home.homeDirectory;
      quicklookMono = typography.roles.mono;

      # --- [SPARKLE] --------------------------------------------------------------------

      sparkleAutoUpdate = {
        SUEnableAutomaticChecks = true;
        SUAutomaticallyUpdate = true;
      };
    in
    {
      targets.darwin.defaults = lib.mkMerge [
        {

          # --- [SCREENSHOTS] ------------------------------------------------------------

          "com.apple.screencapture" = {
            location = "${home}/Downloads";
            disable-shadow = true;
            show-thumbnail = false;
          };

          # --- [MENU_BAR] ---------------------------------------------------------------

          "com.apple.menuextra.clock" = {
            ShowDate = 1;
            ShowDayOfWeek = true;
          };
          "${home}/Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy".isMultiHostEnabled =
            false;
          ${applications.tailscale.id} = sparkleAutoUpdate // {
            TailscaleStartOnLogin = true;
            HideDockIcon = true;
            OnboardingFlow = "hide";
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
            AppleWindowTabbingMode = "manual";
            NSNavPanelExpandedStateForSaveMode = true;
            NSDocumentSaveNewDocumentsToCloud = false;
            NSAutomaticWindowAnimationsEnabled = false;
            NSUseAnimatedFocusRing = false;
            "com.apple.springing.enabled" = true;
            "com.apple.springing.delay" = 0.25;
            AppleSpacesSwitchOnActivate = false;
            AppleActionOnDoubleClick = "Maximize";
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
            "theme-dark" = "base16/${theme.name}";
            "font-family" = quicklookMono;
            "font-size" = typography.surfaces.quicklook.size;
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

      # --- [DEFAULTS_READERS] -----------------------------------------------------------

      home.activation.restartDefaultsReaders = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] (
        {
          Dock = defaults."com.apple.dock";
          Finder = defaults."com.apple.finder";
          SystemUIServer = defaults."com.apple.screencapture";
          ControlCenter = currentHostDefaults."com.apple.controlcenter";
          sharingd = defaults."com.apple.sharingd";
        }
        |> lib.concatMapAttrsStringSep "\n" (
          process: settings:
          # This activate script embeds each domain's settings hash, so the previous generation's script lacks it only after the domain changed
          ''grep -qsF ${builtins.hashString "sha256" (builtins.toJSON settings)} "''${oldGenPath-}/activate" || run /usr/bin/killall -q ${process} || :''
        )
      );

      # --- [SCREEN_CAPTURE_APPROVALS] ---------------------------------------------------

      home.activation.screenCaptureApprovals = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        run ${lib.getExe (pythonFor pkgs)} -I ${./screen-capture-approvals.py}
      '';
    };
}
