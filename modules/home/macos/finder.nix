{
  flake.modules.homeManager.darwin =
    { config, ... }:
    let
      home = config.home.homeDirectory;
    in
    {
      targets.darwin.defaults = {
        # --- [FINDER] -------------------------------------------------------------------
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

        # --- [DESKTOP_SERVICES] ---------------------------------------------------------
        "com.apple.desktopservices".DSDontWriteNetworkStores = true;

        # --- [WINDOW_MANAGEMENT] --------------------------------------------------------
        "com.apple.WindowManager" = {
          EnableStandardClickToShowDesktop = false;
          EnableTilingByEdgeDrag = false;
          EnableTopTilingByEdgeDrag = false;
          EnableTilingOptionAccelerator = false;
          EnableTiledWindowMargins = false;
        };
      };
    };
}
