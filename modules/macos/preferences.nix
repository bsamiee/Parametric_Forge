{ pythonFor, ... }:
{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      apps = config.local.applications;
      home = config.home.homeDirectory;
      devCache = osConfig.local.darwin.devCacheDir or null;

      # --- [DEFAULTS_MANIFEST] ----------------------------------------------------------

      cleanDefaults =
        attrs: lib.filterAttrs (_: v: v != { }) (lib.mapAttrs (_: lib.filterAttrs (_: v: v != null)) attrs);
      toPlistMap = lib.mapAttrs (
        domain: attrs: pkgs.writeText "${domain}.plist" (lib.generators.toPlist { escape = true; } attrs)
      );
      defaultsManifest = (pkgs.formats.json { }).generate "darwin-defaults-manifest.json" {
        allHosts = toPlistMap (cleanDefaults config.targets.darwin.defaults);
        currentHost = toPlistMap (cleanDefaults config.targets.darwin.currentHostDefaults);
        readers = {
          Dock = [
            "com.apple.dock"
            "NSGlobalDomain:AppleSpacesSwitchOnActivate"
          ];
          WindowManager = [ "com.apple.WindowManager" ];
          Finder = [
            "com.apple.finder"
            "NSGlobalDomain:AppleShowAllExtensions"
            "NSGlobalDomain:NSTableViewDefaultSizeMode"
          ];
          SystemUIServer = [ "com.apple.screencapture" ];
          ControlCenter = [
            "com.apple.controlcenter"
            "com.apple.menuextra.clock"
          ];
          sharingd = [ "com.apple.sharingd" ];
        };
      };
    in
    {

      # --- [SCREENSHOTS] ----------------------------------------------------------------

      targets.darwin.defaults."com.apple.screencapture" = {
        location = config.xdg.userDirs.download;
        disable-shadow = true;
        show-thumbnail = false;
      };

      # --- [MENU_BAR] -------------------------------------------------------------------

      targets.darwin.defaults."com.apple.menuextra.clock" = {
        ShowDate = 1;
        ShowDayOfWeek = true;
      };

      # --- [GLOBAL_DOMAIN] --------------------------------------------------------------

      targets.darwin.defaults.NSGlobalDomain = {
        AppleShowAllExtensions = true;
        AppleInterfaceStyle = "Dark";
        AppleIconAppearanceTheme = "RegularDark";
        AppleICUForce24HourTime = true;
        AppleFontSmoothing = 0;
        NSStatusItemSpacing = 12;
        NSStatusItemSelectionPadding = 6;
        NSTableViewDefaultSizeMode = 1;
        NSNavPanelExpandedStateForSaveMode2 = true;
        NSDocumentSaveNewDocumentsToCloud = false;
        NSAutomaticWindowAnimationsEnabled = false;
        NSUseAnimatedFocusRing = false;
        "com.apple.springing.delay" = 0.25;
        "com.apple.sound.beep.sound" = "/System/Library/Sounds/Tink.aiff";
        WebKitDeveloperExtras = true;
      };

      # --- [SEARCH_AND_AI] --------------------------------------------------------------

      targets.darwin.defaults = {
        "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
        "com.apple.CloudSubscriptionFeatures.optIn"."auto_opt_in" = false;
        "com.apple.assistant.backedup"."Enable Offline Mode For Apple Intelligence" = true;
        "com.apple.assistant.support" = {
          "Assistant Enabled" = false;
          "Search Queries Data Sharing Status" = 2;
          "Siri Data Sharing Opt-In Status" = 2;
        };
        "com.apple.suggestions" = {
          SiriCanLearnFromAppBlacklist = [
            "com.apple.python3"
            apps.messages.id
            apps.googleDrive.id
            apps.onedrive.id
            "com.apple.Safari"
            apps.vscode.id
            apps.wezterm.id
          ];
          AppCanShowSiriSuggestionsBlacklist = [
            "com.apple.python3"
            apps.messages.id
            apps.googleDrive.id
            apps.onedrive.id
          ];
        };
        "com.apple.SocialLayer".SharedWithYouEnabled = false;
        "com.apple.Safari" = {
          SuppressSearchSuggestions = true;
          UniversalSearchEnabled = false;
          AllowRemoteAutomation = true;
          IncludeDevelopMenu = true;
        };

        # --- [DEVELOPER_TOOLS]

        "com.apple.dt.Xcode" = {
          DVTTextEditorTrimTrailingWhitespace = true;
          ShowBuildOperationDuration = true;
          IDEBuildingContinueBuildingAfterErrors = true;
          IDEBuildOperationMaxNumberOfConcurrentCompileTasks = 12;
          IDEPackageOnlyUseVersionsFromResolvedFile = true;
          IDESkipMacroFingerprintValidation = true;
          IDESkipPackagePluginFingerprintValidatation = true;
        }
        // lib.optionalAttrs (devCache != null) {
          IDECustomDerivedDataLocation = "${devCache}/xcode/DerivedData";
          IDECustomCompilationCacheLocation = "${devCache}/xcode/CompilationCache";
        };
        "org.swift.swift-build".CompilationCachingDiskSizeLimit = "4G";
        "com.apple.CrashReporter" = {
          DialogType = "none";
          UseUNC = true;
        };

        # --- [SYSTEM_AND_STORAGE]

        "com.apple.LaunchServices".LSQuarantine = false;
        "com.apple.sharingd".DiscoverableMode = "Contacts Only";
        "com.apple.bird"."optimize-storage" = true;
        "com.apple.desktopservices".DSDontWriteUSBStores = true;
        "com.apple.ImageCapture".disableHotPlug = true;
        "com.apple.AdLib".allowIdentifierForAdvertising = false;
      };

      # --- [AIRPLAY_RECEIVER] -----------------------------------------------------------

      targets.darwin.currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.screenCaptureApprovals.paths = [
        (lib.escapeShellArg "${home}/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist")
      ];
      home.activation = {
        setDarwinDefaults = lib.mkForce (
          lib.hm.dag.entryAfter [ "writeBoundary" ] ''
            dry=0
            [[ ! -v DRY_RUN ]] || dry=1
            actions=''${ /usr/bin/osascript -l JavaScript ${./defaults.js} ${defaultsManifest} "$dry"; }
            if [[ -n $actions ]]; then
              while IFS=$'\t' read -r kind arg1 arg2 arg3 arg4; do
                case $kind in
                  write)
                    plist=''${ /usr/bin/base64 -d <<<"$arg4"; }
                    if [[ $arg1 == -currentHost ]]; then
                      run /usr/bin/defaults -currentHost write "$arg2" "$arg3" "$plist"
                    else
                      run /usr/bin/defaults write "$arg2" "$arg3" "$plist"
                    fi
                    ;;
                  restart) run /usr/bin/killall -q "$arg1" || : ;;
                  *) ;;
                esac
              done <<<"$actions"
            fi
          ''
        );
        screenCaptureApprovals = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run ${lib.getExe (pythonFor pkgs)} -I ${./screen-capture-approvals.py}
        '';
      };
    };
}
