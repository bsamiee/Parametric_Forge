{ config, ... }:
let
  inherit (config.local.lib) mkUserService;
in
{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local)
        applications
        host
        theme
        typography
        ;
      inherit (config.targets.darwin) defaults currentHostDefaults;
      home = config.home.homeDirectory;
      quicklookMono = typography.roles.mono;
      sparkleAutoUpdate = {
        SUEnableAutomaticChecks = true;
        SUAutomaticallyUpdate = true;
      };
    in
    {
      targets.darwin = {
        defaults = lib.mkMerge [
          {
            # --- [SCREENSHOTS_AND_CLOCK] ------------------------------------------------
            "com.apple.screencapture" = {
              location = "${home}/Downloads";
              disable-shadow = true;
              show-thumbnail = false;
            };
            "com.apple.menuextra.clock" = {
              ShowDate = 1;
              ShowDayOfWeek = true;
            };

            # --- [GLOBAL_DOMAIN] --------------------------------------------------------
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

            # --- [SEARCH_AND_SAFARI] ----------------------------------------------------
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

            # --- [DEVELOPER_AND_SYSTEM_APPS] --------------------------------------------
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
            ${applications.tailscale.id} = sparkleAutoUpdate // {
              TailscaleStartOnLogin = true;
              HideDockIcon = true;
              OnboardingFlow = "hide";
            };
            "com.apple.LaunchServices".LSQuarantine = false;

            # --- [ARCHIVES_AND_QUICK_LOOK] ----------------------------------------------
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

            # --- [POWER] ----------------------------------------------------------------
            "com.apphousekitchen.aldente-pro" = {
              completelyDisableSleep = 1;
              manualSleepReenableBatteryPercent = 20;
              chargeVal = 80.0;
              displayOffWhenSleepDisabled = true;
              magsafeControl = true;
              dataShareConsent = false;
            };
          }

          # --- [APP_SLEEP] --------------------------------------------------------------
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

        # --- [AIRPLAY_RECEIVER] ---------------------------------------------------------
        currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;
      };

      home.activation = {
        # --- [DEFAULTS_READERS] ---------------------------------------------------------
        # Each reader restarts only when its domain's settings differ from the previous generation's.
        restartDefaultsReaders = lib.hm.dag.entryAfter [ "setDarwinDefaults" ] (
          {
            Dock = defaults."com.apple.dock";
            Finder = defaults."com.apple.finder";
            SystemUIServer = defaults."com.apple.screencapture";
            ControlCenter = currentHostDefaults."com.apple.controlcenter";
          }
          |> lib.concatMapAttrsStringSep "\n" (
            process: settings:
            ''grep -qsF ${builtins.hashString "sha256" (builtins.toJSON settings)} "''${oldGenPath-}/activate" || run /usr/bin/killall -q ${process} || :''
          )
        );

        # --- [SCREEN_CAPTURE_HINTS] -----------------------------------------------------
        screenCaptureHints = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe pkgs.python315} ${./screen-capture-hints.py}
        '';
      };

      # --- [MENU_RECORD] ----------------------------------------------------------------
      imports = [
        (mkUserService {
          name = "menu-record";
          description = "Daily copy of the Biome menu-item stream into XDG state";
          argv = [
            host.shell
            "-fc"
            ''/bin/mkdir -p "$2" && { files=("$1"/*(N.)); (( ! $#files )) || /bin/cp -p -- "$files[@]" "$2"/; } && /bin/rm -f -- "$2"/*(N.m+365)''
            "menu-record"
            "${home}/Library/Biome/streams/restricted/App.MenuItem/local"
            "${config.xdg.stateHome}/menu-record"
          ];
          daily = {
            hour = 13;
            minute = 10;
          };
          lowPriority = true;
        })
      ];
    };
}
