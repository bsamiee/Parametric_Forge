{
  applications,
  config,
  ...
}:
{
  targets.darwin.defaults = {
    # --- [DOCK_CONFIGURATION]
    "com.apple.dock" = {
      orientation = "bottom";
      tilesize = 28;
      largesize = 128;
      magnification = false;
      autohide = false;
      show-process-indicators = true;
      show-recents = false;
      static-only = false;
      minimize-to-application = true;
      mineffect = "scale";
      launchanim = false;
      expose-group-apps = false;
      mru-spaces = false;
      appswitcher-all-displays = false;
      autohide-delay = 0.0;
      autohide-time-modifier = 0.0;
      scroll-to-open = false;
      slow-motion-allowed = false;
      mouse-over-hilite-stack = false;
      showAppExposeGestureEnabled = true;
      showMissionControlGestureEnabled = true;
      showDesktopGestureEnabled = true;
      wvous-tl-corner = 1;
      wvous-tr-corner = 1;
      wvous-bl-corner = 1;
      wvous-br-corner = 1;
      no-bouncing = false;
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
    # --- [FINDER_CONFIGURATION]
    "com.apple.finder" = {
      CreateDesktop = true;
      ShowExternalHardDrivesOnDesktop = true;
      ShowHardDrivesOnDesktop = false;
      ShowMountedServersOnDesktop = true;
      ShowRemovableMediaOnDesktop = true;
      FXDefaultSearchScope = "SCcf";
      FXPreferredViewStyle = "Nlsv";
      AppleShowAllExtensions = true;
      _FXSortFoldersFirst = true;
      NewWindowTarget = "PfLo";
      NewWindowTargetPath = "file://${config.home.homeDirectory}/Downloads/";
      ShowPathbar = true;
      ShowStatusBar = false;
      _FXShowPosixPathInTitle = false;
      QuitMenuItem = false;
      FXEnableExtensionChangeWarning = false;
      FXRemoveOldTrashItems = true;
      _FXSortFoldersFirstOnDesktop = true;
      _FXEnableColumnAutoSizing = true;
      ShowRecentTags = false;
      FavoriteTagNames = [ ];
      ShowSidebar = true;
      SidebarShowingiCloudDesktop = false;
      SidebarShowingSignedIntoiCloud = true;
      FXArrangeGroupViewBy = "Name";
      FXPreferredGroupBy = "None";
    };
    "com.apple.desktopservices".DSDontWriteNetworkStores = true;
    # --- [WINDOW_MANAGEMENT]
    "com.apple.WindowManager" = {
      GloballyEnabled = false;
      EnableStandardClickToShowDesktop = false;
      AutoHide = false;
      AppWindowGroupingBehavior = true;
      HideDesktop = true;
      StandardHideDesktopIcons = false;
      StandardHideWidgets = false;
      StageManagerHideWidgets = false;
      EnableTilingByEdgeDrag = false;
      EnableTopTilingByEdgeDrag = false;
      EnableTilingOptionAccelerator = false;
      EnableTiledWindowMargins = false;
    };
    # --- [SPACES_CONFIGURATION]
    "com.apple.spaces".spans-displays = false;
    # --- [GLOBAL_SYSTEM_DEFAULTS]
    NSGlobalDomain = {
      AppleInterfaceStyle = "Dark";
      AppleInterfaceStyleSwitchesAutomatically = false;
      AppleIconAppearanceTheme = "RegularDark";
      _HIHideMenuBar = false;
      AppleShowScrollBars = "WhenScrolling";
      AppleScrollerPagingBehavior = false;
      AppleICUForce24HourTime = true;
      AppleTemperatureUnit = "Fahrenheit";
      AppleMeasurementUnits = "Inches";
      AppleMetricUnits = false;
      AppleFontSmoothing = 0;
      NSStatusItemSpacing = 12;
      NSStatusItemSelectionPadding = 6;
      NSTableViewDefaultSizeMode = 1;
      AppleWindowTabbingMode = "manual";
      NSNavPanelExpandedStateForSaveMode = true;
      PMPrintingExpandedStateForPrint = true;
      NSDocumentSaveNewDocumentsToCloud = false;
      NSWindowResizeTime = 0.001;
      NSWindowShouldDragOnGesture = false;
      NSAutomaticWindowAnimationsEnabled = false;
      NSUseAnimatedFocusRing = false;
      NSScrollAnimationEnabled = true;
      AppleShowAllFiles = false;
      NSDisableAutomaticTermination = false;
      NSTextShowsControlCharacters = false;
      "com.apple.springing.enabled" = true;
      "com.apple.springing.delay" = 0.25;
      AppleSpacesSwitchOnActivate = false;
      AppleActionOnDoubleClick = "Maximize";
      AppleMenuBarVisibleInFullscreen = true;
    };
  };
}
