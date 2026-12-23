{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.epic = {
    id = "com.epicgames.EpicGamesLauncher";
    path = "/Applications/Epic Games Launcher.app";
    cask = "epic-games";
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    { pkgs, unpackDebugpy, ... }:
    {
      home.sessionVariables.UE_PYTHONPATH = "${unpackDebugpy "unreal-debugpy"}";
      xdg.configFile."Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".source =
        (pkgs.formats.xml { }).generate "BuildConfiguration.xml"
          {
            Configuration = {
              "@xmlns" = "https://www.unrealengine.com/BuildConfiguration";
              BuildConfiguration.bUseDSYMFiles = true;
            };
          };
    };
}
