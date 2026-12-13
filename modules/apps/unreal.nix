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
      # Each linked tool name reaches the dispatcher as its command argument
      engineDispatcher = pkgs.writeShellApplication {
        name = "unreal-engine-cli";
        text = ''exec ${lib.getExe (pythonFor pkgs)} ${./unreal-engine-cli.py} ${
          (pkgs.formats.json { }).generate "unreal-engine-cli.json" {
            bins = engineBins;
            launcher = "${support}/Epic/UnrealEngineLauncher/LauncherInstalled.dat";
            registrations = "${support}/Epic/UnrealEngine/Install.ini";
          }
        } "''${0##*/}" "$@"'';
      };
    in
    {

      # --- [PACKAGES]

      home.packages = [
        (
          engineBins
          |> lib.mapAttrs' (
            name: _: lib.nameValuePair "bin/${name}" (lib.getExe' engineDispatcher "unreal-engine-cli")
          )
          |> pkgs.linkFarm "unreal-engine-cli-bins"
        )
      ];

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
