{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let
      apps = config.local.applications;
      inherit (config.targets.darwin) defaults currentHostDefaults;

      # --- [READERS] --------------------------------------------------------------------

      # Processes that cache a domain restart only when the values they read change
      readers = {
        Dock = [
          "com.apple.dock"
          "NSGlobalDomain:AppleSpacesSwitchOnActivate"
        ];
        WindowManager = [ "com.apple.WindowManager" ];
        Finder = [
          apps.finder.id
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
      read =
        selector:
        let
          path = lib.splitString ":" selector;
        in
        map (lib.attrByPath path null) [
          defaults
          currentHostDefaults
        ];

      # --- [MULTITOUCH] -----------------------------------------------------------------

      trackpad = {
        ActuationStrength = 0;
        ActuateDetents = false;
        ForceSuppressed = true;
        TrackpadThreeFingerTapGesture = 0;
        # Horizontal swipes move between Spaces, the VM's full-screen Space included
        TrackpadThreeFingerHorizSwipeGesture = 2;
        TrackpadFourFingerHorizSwipeGesture = 2;
      };
      magicmouse.MouseButtonMode = "TwoButton";
    in
    {

      # --- [DEFAULTS] -------------------------------------------------------------------

      targets.darwin.defaults = {

        # --- [DOCK]

        "com.apple.dock" = {
          tilesize = 28;
          show-recents = false;
          minimize-to-application = true;
          mineffect = "scale";
          launchanim = false;
          mru-spaces = false;
          autohide = false;
          autohide-delay = 0.0;
          autohide-time-modifier = 0.0;
          expose-group-apps = false;
          enterMissionControlByTopWindowDrag = false;
          showAppExposeGestureEnabled = true;
          wvous-tl-corner = 1;
          wvous-tr-corner = 1;
          wvous-bl-corner = 1;
          wvous-br-corner = 1;
          enable-spring-load-actions-on-all-items = true;
          persistent-apps = [
            { spacer = { }; }
          ]
          ++ map (name: apps.${name}.path) [
            "drafts"
            "vscode"
            "arc"
            "chrome"
            "wezterm"
            "t3Code"
            "chatgpt"
            "superhuman"
            "messages"
            "figma"
            "indesign"
            "illustrator"
            "photoshop"
            "acrobat"
            "epic"
          ];
          persistent-others = [ ];
        };

        # --- [WINDOW_MANAGER]

        "com.apple.WindowManager" = {
          EnableStandardClickToShowDesktop = false;
          EnableTilingByEdgeDrag = false;
          EnableTopTilingByEdgeDrag = false;
          EnableTilingOptionAccelerator = false;
          EnableTiledWindowMargins = false;
        };

        # --- [FINDER]

        ${apps.finder.id} = {
          ShowMountedServersOnDesktop = true;
          FXDefaultSearchScope = "SCcf";
          FXPreferredViewStyle = "Nlsv";
          _FXSortFoldersFirst = true;
          NewWindowTarget = "PfLo";
          NewWindowTargetPath = "file://${
            lib.concatMapStringsSep "/" lib.escapeURL (lib.splitString "/" config.xdg.userDirs.download)
          }/";
          ShowPathbar = true;
          ShowStatusBar = true;
          FXEnableExtensionChangeWarning = false;
          FXRemoveOldTrashItems = true;
          _FXSortFoldersFirstOnDesktop = true;
          ShowRecentTags = false;
        };

        # --- [SCREENSHOTS]

        "com.apple.screencapture" = {
          location = config.xdg.userDirs.download;
          disable-shadow = true;
          show-thumbnail = false;
        };

        # --- [SPACES]

        # Each display keeps its own Spaces, which full-screen apps on other displays need; applies at next login
        "com.apple.spaces".spans-displays = false;

        # --- [MENU_BAR]

        # Settings' popup state and AppKit's keys agree on "Never" hide
        "com.apple.controlcenter".AutoHideMenuBarOption = 3;

        "com.apple.menuextra.clock" = {
          ShowDate = 1;
          ShowDayOfWeek = true;
        };

        # --- [TRACKPAD_AND_MOUSE]

        "com.apple.AppleMultitouchTrackpad" = trackpad;
        "com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad;
        "com.apple.AppleMultitouchMouse" = magicmouse;
        "com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;

        # --- [KEYBOARD]

        "com.apple.HIToolbox".AppleFnUsageType = 1;

        # --- [GLOBAL_DOMAIN]

        NSGlobalDomain = {
          # AppleInterfaceStyle exists only in dark mode; light leaves the key to the user
          AppleInterfaceStyle = { dark = "Dark"; }.${config.local.theme.polarity} or null;
          AppleIconAppearanceTheme = "Regular${lib.strings.toSentenceCase config.local.theme.polarity}";
          AppleICUForce24HourTime = true;
          AppleFontSmoothing = 0;
          AppleShowAllExtensions = true;
          AppleWindowTabbingMode = "manual";
          AppleSpacesSwitchOnActivate = false;
          AppleMenuBarVisibleInFullscreen = true;
          _HIHideMenuBar = false;
          AppleActionOnDoubleClick = "Maximize";
          InitialKeyRepeat = 15;
          KeyRepeat = 2;
          ApplePressAndHoldEnabled = false;
          AppleKeyboardUIMode = 2;
          AppleEnableMouseSwipeNavigateWithScrolls = false;
          AppleEnableSwipeNavigateWithScrolls = false;
          NSStatusItemSpacing = 12;
          NSStatusItemSelectionPadding = 6;
          NSTableViewDefaultSizeMode = 1;
          NSNavPanelExpandedStateForSaveMode2 = true;
          NSDocumentSaveNewDocumentsToCloud = false;
          NSAutomaticWindowAnimationsEnabled = false;
          NSUseAnimatedFocusRing = false;
          NSAutomaticCapitalizationEnabled = false;
          NSAutomaticSpellingCorrectionEnabled = false;
          NSAutomaticPeriodSubstitutionEnabled = false;
          NSAutomaticQuoteSubstitutionEnabled = false;
          NSAutomaticDashSubstitutionEnabled = false;
          "com.apple.trackpad.forceClick" = false;
          "com.apple.mouse.linear" = true;
          "com.apple.springing.delay" = 0.25;
          "com.apple.sound.beep.sound" = "/System/Library/Sounds/Tink.aiff";
        };

        # --- [SEARCH_AND_AI]

        "com.apple.Spotlight".EnabledPreferenceRules = [ "Custom.relatedContents" ];
        "com.apple.CloudSubscriptionFeatures.optIn"."auto_opt_in" = false;
        "com.apple.suggestions" =
          let
            private = [
              "com.apple.python3"
              apps.messages.id
              apps.googleDrive.id
              apps.onedrive.id
            ];
          in
          {
            SiriCanLearnFromAppBlacklist = private ++ [
              "com.apple.Safari"
              apps.vscode.id
              apps.wezterm.id
            ];
            AppCanShowSiriSuggestionsBlacklist = private;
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

      # --- [CURRENT_HOST] ---------------------------------------------------------------

      targets.darwin.currentHostDefaults = {
        "com.apple.controlcenter".AirplayReceiverEnabled = false;
        # Per-host copies the Trackpad settings pane pairs with the driver keys
        NSGlobalDomain = {
          "com.apple.trackpad.threeFingerHorizSwipeGesture" = trackpad.TrackpadThreeFingerHorizSwipeGesture;
          "com.apple.trackpad.fourFingerHorizSwipeGesture" = trackpad.TrackpadFourFingerHorizSwipeGesture;
        };
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps = {
        setDarwinDefaults.key = builtins.toJSON {
          inherit (config.targets.darwin) defaults currentHostDefaults;
        };
      }
      // lib.mapAttrs' (
        reader: selectors:
        lib.nameValuePair "restart${reader}" { key = builtins.toJSON (map read selectors); }
      ) readers;
      home.activation = lib.mapAttrs' (
        reader: _:
        lib.nameValuePair "restart${reader}" (
          lib.hm.dag.entryAfter [ "setDarwinDefaults" ] "run /usr/bin/killall -q ${reader} || :"
        )
      ) readers;
    };
}
