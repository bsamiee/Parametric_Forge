{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      pkgs,
      unpackDebugpy,
      ...
    }:
    {
      local.applications.epic = {
        id = "com.epicgames.eglv2";
        path = "${config.home.homeDirectory}/Applications/Epic Games Launcher.app";
      };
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
