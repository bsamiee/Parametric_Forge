{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) applications theme typography;
      home = config.home.homeDirectory;
      preferences = "${home}/Library/Preferences";
      trackpad = {
        ActuationStrength = 0;
        ActuateDetents = false;
        ForceSuppressed = true;
      };
      magicmouse.MouseButtonMode = "TwoButton";
      quicklookMono = typography.roles.${typography.surfaces.quicklook.family};
      quicklookMonoPostScript = "${builtins.replaceStrings [ " " ] [ "" ] quicklookMono}-Regular";
      appSleepDisabled =
        lib.genAttrs
          (map (name: applications.${name}.id) [
            "wezterm"
            "chatgpt"
            "antigravity"
            "claude"
            "vscode"
          ])
          (_: {
            NSAppSleepDisabled = true;
          });
    in
    {
      targets.darwin = {
        defaults = lib.mkMerge [
          {
            # --- [TRACKPAD_AND_MOUSE]
            "com.apple.AppleMultitouchTrackpad" = trackpad;
            "com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad // {
              TrackpadThreeFingerTapGesture = 0;
            };
            "com.apple.AppleMultitouchMouse" = magicmouse;
            "com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;
            "com.apple.HIToolbox".AppleFnUsageType = 1;

            # --- [DOCK]
            "com.apple.dock" = {
              tilesize = 28;
              show-recents = false;
              minimize-to-application = true;
              mineffect = "scale";
              launchanim = false;
              mru-spaces = false;
              showAppExposeGestureEnabled = true;
              showMissionControlGestureEnabled = true;
              showDesktopGestureEnabled = true;
              wvous-tl-corner = 1;
              wvous-tr-corner = 1;
              wvous-bl-corner = 1;
              wvous-br-corner = 1;
              enable-spring-load-actions-on-all-items = true;
              persistent-apps = [
                { spacer = { }; }
              ]
              ++ map (name: applications.${name}.path) [
                "drafts"
                "vscode"
                "arc"
                "chrome"
                "wezterm"
                "chatgpt"
                "antigravity"
                "claude"
                "superhuman"
                "messages"
                "indesign"
                "photoshop"
                "illustrator"
                "acrobat"
                "epic"
              ];
              persistent-others = [ ];
            };

            # --- [FINDER_AND_WINDOW_MANAGEMENT]
            "com.apple.finder" = {
              ShowMountedServersOnDesktop = true;
              FXDefaultSearchScope = "SCcf";
              FXPreferredViewStyle = "Nlsv";
              _FXSortFoldersFirst = true;
              NewWindowTarget = "PfLo";
              NewWindowTargetPath = "file://${home}/Downloads/";
              ShowPathbar = true;
              FXEnableExtensionChangeWarning = false;
              FXRemoveOldTrashItems = true;
              _FXSortFoldersFirstOnDesktop = true;
              _FXEnableColumnAutoSizing = true;
              ShowRecentTags = false;
              FavoriteTagNames = [ ];
              SidebarShowingiCloudDesktop = false;
            };
            "com.apple.desktopservices".DSDontWriteNetworkStores = true;
            "com.apple.WindowManager" = {
              EnableStandardClickToShowDesktop = false;
              EnableTilingByEdgeDrag = false;
              EnableTopTilingByEdgeDrag = false;
              EnableTilingOptionAccelerator = false;
              EnableTiledWindowMargins = false;
            };

            # --- [SCREENSHOTS_AND_CLOCK]
            "com.apple.screencapture" = {
              location = "${home}/Downloads";
              disable-shadow = true;
              show-thumbnail = false;
            };
            "com.apple.menuextra.clock" = {
              ShowDate = 1;
              ShowDayOfWeek = true;
            };

            # --- [GLOBAL_DOMAIN]
            NSGlobalDomain = {
              InitialKeyRepeat = 15;
              KeyRepeat = 2;
              ApplePressAndHoldEnabled = false;
              AppleKeyboardUIMode = 2;
              NSAutomaticCapitalizationEnabled = false;
              NSAutomaticSpellingCorrectionEnabled = false;
              NSAutomaticPeriodSubstitutionEnabled = false;
              NSAutomaticQuoteSubstitutionEnabled = false;
              NSAutomaticDashSubstitutionEnabled = false;
              NSAutomaticInlinePredictionEnabled = false;
              "com.apple.trackpad.forceClick" = false;
              AppleEnableMouseSwipeNavigateWithScrolls = false;
              AppleEnableSwipeNavigateWithScrolls = false;
              "com.apple.mouse.linear" = true;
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

            # --- [SEARCH_AND_SAFARI]
            "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
            "com.apple.assistant.support"."Search Queries Data Sharing Status" = 2;
            "com.apple.suggestions".SiriCanLearnFromAppBlacklist = [
              "com.apple.python3"
              "com.apple.MobileSMS"
            ];
            "com.apple.SocialLayer".SharedWithYouEnabled = false;
            "com.apple.Safari" = {
              SuppressSearchSuggestions = true;
              UniversalSearchEnabled = false;
              AllowRemoteAutomation = true;
              IncludeDevelopMenu = true;
            };

            # --- [DEVELOPER_AND_SYSTEM_APPS]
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
            "${home}/Library/Group Containers/8C7439RJLG.group.codes.rambo.AirBuddy/Library/Preferences/8C7439RJLG.group.codes.rambo.AirBuddy".isMultiHostEnabled =
              false;
            ${applications.tailscale.id} = {
              TailscaleStartOnLogin = true;
              HideDockIcon = true;
              OnboardingFlow = "hide";
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
            };
            "com.apple.LaunchServices".LSQuarantine = false;

            # --- [ARCHIVES_AND_QUICK_LOOK]
            ${applications.betterzip.id} = {
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              MIBDirectExtractByDefault = true;
              MIBShowFinderButton = true;
              MIBShowFinderContextualMenu = true;
              MIBShowAdditionalFinderActions = true;
              MIBDontQuarantineApps = true;
              MIBPostNotifications = true;
              MIBMenubarItem = false;
            };
            ${applications.suspiciousPackage.id} = {
              NSFixedPitchFont = quicklookMonoPostScript;
              NSFixedPitchFontSize = 12;
            };
            "org.sbarex.QLMarkdown" = {
              "qlmarkdown-suppress-editor-warning" = true;
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              SUSendProfileInfo = false;
            };
            "org.sbarex.SourceCodeSyntaxHighlight" = {
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
              SUSendProfileInfo = false;
            };
            "${preferences}/org.sbarex.SourceCodeSyntaxHighlight" = {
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

            # --- [VIRTUALIZATION_AND_POWER]
            "com.parallels.Parallels Desktop" = {
              "Application preferences.Check for updates" = 2;
              "Application preferences.Download updates automatically" = 1;
              "ProductPromo.ForcePromoOff" = 1;
              "WelcomeScreenPromo.PromoOff" = 1;
            };
            "com.apphousekitchen.aldente-pro" = {
              completelyDisableSleep = 1;
              manualSleepReenableBatteryPercent = 20;
              chargeVal = 80.0;
              displayOffWhenSleepDisabled = true;
              magsafeControl = true;
              dataShareConsent = false;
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
          }
          appSleepDisabled
        ];

        # --- [AIRPLAY_RECEIVER]
        currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;
      };
    };
}
