{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    {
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
    };
}
