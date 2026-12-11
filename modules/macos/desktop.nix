{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    let

      # --- [MULTITOUCH] -----------------------------------------------------------------

      trackpad = {
        ActuationStrength = 0;
        ActuateDetents = false;
        ForceSuppressed = true;
        TrackpadThreeFingerTapGesture = 0;
      };
      magicmouse.MouseButtonMode = "TwoButton";
    in
    {

      # --- [DOCK] -----------------------------------------------------------------------

      targets.darwin.defaults."com.apple.dock" = {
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
        ++ map (name: config.local.applications.${name}.path) [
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

      # --- [WINDOW_MANAGER] -------------------------------------------------------------

      targets.darwin.defaults."com.apple.WindowManager" = {
        EnableStandardClickToShowDesktop = false;
        EnableTilingByEdgeDrag = false;
        EnableTopTilingByEdgeDrag = false;
        EnableTilingOptionAccelerator = false;
        EnableTiledWindowMargins = false;
      };

      # --- [FINDER] ---------------------------------------------------------------------

      targets.darwin.defaults."com.apple.finder" = {
        ShowMountedServersOnDesktop = true;
        FXDefaultSearchScope = "SCcf";
        FXPreferredViewStyle = "Nlsv";
        _FXSortFoldersFirst = true;
        NewWindowTarget = "PfLo";
        NewWindowTargetPath = "file://${
          lib.concatMapStringsSep "/" lib.escapeURL (lib.splitString "/" config.xdg.userDirs.download)
        }/";
        ShowPathbar = true;
        FXEnableExtensionChangeWarning = false;
        FXRemoveOldTrashItems = true;
        _FXSortFoldersFirstOnDesktop = true;
        _FXEnableColumnAutoSizing = true;
        ShowRecentTags = false;
        FavoriteTagNames = [ ];
        SidebarShowingiCloudDesktop = false;
      };

      # --- [DESKTOP_SERVICES] -----------------------------------------------------------

      targets.darwin.defaults."com.apple.desktopservices".DSDontWriteNetworkStores = true;

      # --- [TRACKPAD_AND_MOUSE] ---------------------------------------------------------

      targets.darwin.defaults."com.apple.AppleMultitouchTrackpad" = trackpad;
      targets.darwin.defaults."com.apple.driver.AppleBluetoothMultitouch.trackpad" = trackpad;
      targets.darwin.defaults."com.apple.AppleMultitouchMouse" = magicmouse;
      targets.darwin.defaults."com.apple.driver.AppleBluetoothMultitouch.mouse" = magicmouse;

      # --- [KEYBOARD] -------------------------------------------------------------------

      targets.darwin.defaults."com.apple.HIToolbox".AppleFnUsageType = 1;

      # --- [GLOBAL_DOMAIN] --------------------------------------------------------------

      targets.darwin.defaults.NSGlobalDomain = {
        AppleWindowTabbingMode = "manual";
        AppleSpacesSwitchOnActivate = false;
        AppleActionOnDoubleClick = "Maximize";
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
      };
    };
}
