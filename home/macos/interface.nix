{
  applications,
  config,
  ...
}:
{
  targets.darwin.defaults = {
    # --- [DOCK_CONFIGURATION]
    "com.apple.dock" = {
      tilesize = 28;
      show-recents = false;
      minimize-to-application = true;
      mineffect = "scale";
      launchanim = false;
      expose-group-apps = false;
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
    # --- [FINDER_CONFIGURATION]
    "com.apple.finder" = {
      ShowExternalHardDrivesOnDesktop = true;
      ShowMountedServersOnDesktop = true;
      ShowRemovableMediaOnDesktop = true;
      FXDefaultSearchScope = "SCcf";
      FXPreferredViewStyle = "Nlsv";
      AppleShowAllExtensions = true;
      _FXSortFoldersFirst = true;
      NewWindowTarget = "PfLo";
      NewWindowTargetPath = "file://${config.home.homeDirectory}/Downloads/";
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
    # --- [WINDOW_MANAGEMENT]
    "com.apple.WindowManager" = {
      GloballyEnabled = false;
      EnableStandardClickToShowDesktop = false;
      HideDesktop = true;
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
      AppleICUForce24HourTime = true;
      AppleFontSmoothing = 0;
      NSStatusItemSpacing = 12;
      NSStatusItemSelectionPadding = 6;
      NSTableViewDefaultSizeMode = 1;
      AppleWindowTabbingMode = "manual";
      NSNavPanelExpandedStateForSaveMode = true;
      NSNavPanelExpandedStateForSaveMode2 = true;
      PMPrintingExpandedStateForPrint = true;
      PMPrintingExpandedStateForPrint2 = true;
      NSDocumentSaveNewDocumentsToCloud = false;
      NSWindowResizeTime = 0.001;
      NSWindowShouldDragOnGesture = false;
      NSAutomaticWindowAnimationsEnabled = false;
      NSUseAnimatedFocusRing = false;
      "com.apple.springing.enabled" = true;
      "com.apple.springing.delay" = 0.25;
      AppleSpacesSwitchOnActivate = false;
      AppleActionOnDoubleClick = "Maximize";
    };
  };
}
