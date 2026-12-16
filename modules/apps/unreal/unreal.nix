{ pythonFor, ... }:
{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.epic = {
    id = "com.epicgames.EpicGamesLauncher";
    path = "/Applications/Epic Games Launcher.app";
    cask = "epic-games";
    spotlightExclude = [ "Library/Application Support/Epic" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      unpackDebugpy,
      ...
    }:
    let

      # --- [PATHS]

      support = "${config.home.homeDirectory}/Library/Application Support";

      # --- [UNREAL_ENGINE_CLI]

      engineBins =
        lib.genAttrs [
          "UnrealPak"
          "UnrealEditor-Cmd"
          "UnrealEditor-Mac-DebugGame-Cmd"
          "UnrealAtoS"
          "UnrealTraceServer"
          "UnrealObjectPtrTool"
          "zen"
        ] (name: "Binaries/Mac/${name}")
        // lib.genAttrs [ "RunUAT" "RunUBT" ] (name: "Build/BatchFiles/${name}.sh")
        // {
          UnrealInsights = "Binaries/Mac/UnrealInsights.app/Contents/MacOS/UnrealInsights";
        };
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = lib.mapAttrsToList (
        name: binary:
        pkgs.writeScriptBin name ''
          #!${lib.getExe (pythonFor pkgs)}
          ${builtins.replaceStrings [ "@binary@" ] [ binary ] (builtins.readFile ./engine-cli.py)}
        ''
      ) engineBins;

      # --- [CONFIG_FILES]

      xdg.dataFile."unreal/python".source = unpackDebugpy "unreal-debugpy";

      # Unreal and UnrealBuildTool read these layers and never write them; force replaces copies an earlier seed left
      home.file =
        lib.mapAttrs'
          (
            name: sections:
            lib.nameValuePair "${support}/Epic/Unreal Engine/Engine/Config/${name}.ini" {
              force = true;
              text = lib.generators.toINI { } sections;
            }
          )
          {
            UserEngine."/Script/PythonScriptPlugin.PythonScriptPluginSettings"."+AdditionalPaths" =
              ''(Path="${config.xdg.dataHome}/unreal/python")'';
            UserEditorSettings = {
              "/Script/UnrealEd.CrashReportsPrivacySettings".bSendUnattendedBugReports = false;
              "/Script/UnrealEd.AnalyticsPrivacySettings".bSendUsageData = false;
            };
          };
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
