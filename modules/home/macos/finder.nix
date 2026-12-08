{
  flake.modules.homeManager.darwin =
    { config, ... }:
    {
      # --- [FINDER] ---------------------------------------------------------------------

      targets.darwin.defaults."com.apple.finder" = {
        ShowMountedServersOnDesktop = true;
        FXDefaultSearchScope = "SCcf";
        FXPreferredViewStyle = "Nlsv";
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

      # --- [DESKTOP_SERVICES] -----------------------------------------------------------

      targets.darwin.defaults."com.apple.desktopservices".DSDontWriteNetworkStores = true;
    };
}
