{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      apps = config.local.applications;

      # --- [DEFAULTS_MANIFEST] ----------------------------------------------------------

      cleanDefaults =
        attrs: lib.filterAttrs (_: v: v != { }) (lib.mapAttrs (_: lib.filterAttrs (_: v: v != null)) attrs);
      defaultsManifest = (pkgs.formats.plist { }).generate "darwin-defaults.plist" {
        allHosts = cleanDefaults config.targets.darwin.defaults;
        currentHost = cleanDefaults config.targets.darwin.currentHostDefaults;
        initialApps = cleanDefaults config.local.applicationDefaults;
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

      local.applicationDefaults.NSGlobalDomain.AppleShowAllExtensions = true;
      targets.darwin.defaults.NSGlobalDomain = {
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
      };

      # --- [DEFAULTS] -------------------------------------------------------------------

      targets.darwin.defaults = {

        # --- [SEARCH_AND_AI]

        "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
        "com.apple.CloudSubscriptionFeatures.optIn"."auto_opt_in" = false;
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
        "com.apple.CrashReporter" = {
          DialogType = "none";
          UseUNC = true;
        };

        # --- [SYSTEM_AND_STORAGE]

        "com.apple.LaunchServices".LSQuarantine = false;
        "com.apple.sharingd".DiscoverableMode = "Contacts Only";
        "com.apple.desktopservices" = {
          DSDontWriteNetworkStores = true;
          DSDontWriteUSBStores = true;
        };
        "com.apple.ImageCapture".disableHotPlug = true;
        "com.apple.AdLib".allowIdentifierForAdvertising = false;
      };

      # --- [AIRPLAY_RECEIVER] -----------------------------------------------------------

      targets.darwin.currentHostDefaults."com.apple.controlcenter".AirplayReceiverEnabled = false;

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.setDarwinDefaults = lib.mkForce (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            initial=0 status=0
            [[ -v oldGenPath ]] || initial=1
            readers=''${ /usr/bin/osascript -l JavaScript ${./defaults.js} ${defaultsManifest} "''${DRY_RUN+1}" "$initial"; } || status=$?
            if [[ -n $readers ]]; then
              mapfile -t readers_to_restart <<<"$readers"
              run /usr/bin/killall -q "''${readers_to_restart[@]}" || :
            fi
            exit "$status"
          )
        ''
      );
    };
}
