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
      home.file."Documents/UnrealEngine/Python/debugpy".source =
        "${unpackDebugpy "unreal-debugpy"}/debugpy";
      xdg.configFile."Unreal Engine/UnrealBuildTool/BuildConfiguration.xml" = {
        force = true;
        source = (pkgs.formats.xml { }).generate "BuildConfiguration.xml" {
          Configuration = {
            "@xmlns" = "https://www.unrealengine.com/BuildConfiguration";
            BuildConfiguration.bUseDSYMFiles = true;
          };
        };
      };
    };
}
