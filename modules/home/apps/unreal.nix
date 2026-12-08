{
  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      unpackDebugpy,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      support = "${config.home.homeDirectory}/Library/Application Support";

      # --- [UNREAL_ENGINE_CLI] ----------------------------------------------------------

      engines = "${support}/Epic/UnrealEngineLauncher/LauncherInstalled.dat";
      engineBins = {
        UnrealPak = "Binaries/Mac/UnrealPak";
        UnrealEditor-Cmd = "Binaries/Mac/UnrealEditor-Cmd";
        UnrealEditor-Mac-DebugGame-Cmd = "Binaries/Mac/UnrealEditor-Mac-DebugGame-Cmd";
        UnrealAtoS = "Binaries/Mac/UnrealAtoS";
        UnrealInsights = "Binaries/Mac/UnrealInsights.app/Contents/MacOS/UnrealInsights";
        UnrealTraceServer = "Binaries/Mac/UnrealTraceServer";
        UnrealObjectPtrTool = "Binaries/Mac/UnrealObjectPtrTool";
        zen = "Binaries/Mac/zen";
        RunUAT = "Build/BatchFiles/RunUAT.sh";
        RunUBT = "Build/BatchFiles/RunUBT.sh";
      };
      engineDispatcher = pkgs.writeShellApplication {
        name = "unreal-engine-cli";
        runtimeInputs = [ pkgs.jq ];
        text = ''
          shopt -s nullglob
          cmd=''${0##*/}
          case "$cmd" in
          ${lib.concatMapAttrsStringSep "\n" (
            name: rel: "  ${lib.escapeShellArg name}) rel=${lib.escapeShellArg rel} ;;"
          ) engineBins}
            *)
              printf 'unreal-engine-cli: unknown command: %s\n' "$cmd" >&2
              exit 2
              ;;
          esac
          project="" folder=$PWD
          while :; do
            files=("$folder"/*.uproject)
            ((''${#files[@]})) && { project=''${files[-1]}; break; }
            [[ $folder == / ]] && break
            folder=''${folder%/*}
            folder=''${folder:-/}
          done
          if [[ -n $project ]]; then
            engine=''${ jq -rs --arg cmd "$cmd" --arg p "$project" --arg e ${lib.escapeShellArg engines} '
              (.[0].EngineAssociation // "") as $a
              | [.[1].InstallationList[] | select(.AppName == "UE_\($a)") | .InstallLocation][0]
              // error("\($cmd): \($p) names engine \($a), which \($e) lists no install of")
            ' "$project" ${lib.escapeShellArg engines}; }
          else
            engine=''${ jq -r --arg e ${lib.escapeShellArg engines} '
              [.InstallationList[] | select(.AppName | test("^UE_[0-9]+[.][0-9]+$"))]
              | max_by(.AppName[3:] | split(".") | map(tonumber))
              // error("\($e) lists no UE_<major>.<minor> engine")
              | .InstallLocation
            ' ${lib.escapeShellArg engines}; }
          fi
          exec "$engine/Engine/$rel" "$@"
        '';
      };
    in
    {

      # --- [CATALOG] --------------------------------------------------------------------

      local.applications.epic = {
        id = "com.epicgames.EpicGamesLauncher";
        path = "/Applications/Epic Games Launcher.app";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (
          engineBins
          |> lib.mapAttrs' (name: _: lib.nameValuePair "bin/${name}" (lib.getExe engineDispatcher))
          |> pkgs.linkFarm "unreal-engine-cli-bins"
        )
      ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file =
        let
          userConfig = {
            UserEngine = {
              "/Script/PythonScriptPlugin.PythonScriptPluginSettings" = {
                bRemoteExecution = true;
                "+AdditionalPaths" = ''(Path="${unpackDebugpy "unreal-debugpy"}")'';
              };
              "Core.Log" = {
                LogPython = "Verbose";
                LogPythonRemoteExecution = "Verbose";
                LogModelContextProtocol = "Verbose";
                LogRemoteControl = "Verbose";
              };
            };
            UserEditorPerProjectUserSettings = {
              "/Script/PythonScriptPlugin.PythonScriptPluginUserSettings" = {
                bDeveloperMode = true;
                TypeHintingMode = "TypeChecker";
              };
              "/Script/ModelContextProtocolEngine.ModelContextProtocolSettings".bAutoStartServer = true;
            };
            UserEditorSettings = {
              "/Script/UnrealEd.CrashReportsPrivacySettings".bSendUnattendedBugReports = false;
              "/Script/UnrealEd.AnalyticsPrivacySettings".bSendUsageData = false;
            };
          };
        in
        lib.mapAttrs' (
          name: sections:
          lib.nameValuePair "${support}/Epic/Unreal Engine/Engine/Config/${name}.ini" {
            text = lib.generators.toINI { } sections;
          }
        ) userConfig
        // {
          "${support}/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".source =
            (pkgs.formats.xml { }).generate "BuildConfiguration.xml"
              {
                Configuration = {
                  "@xmlns" = "https://www.unrealengine.com/BuildConfiguration";
                  BuildConfiguration = {
                    bAllowUBAExecutor = false;
                    bUseDSYMFiles = true;
                  };
                };
              };
        };

      # --- [LAUNCHER_AUTO_UPDATE] -------------------------------------------------------

      home.activation.setUnrealEngineAutoUpdate =
        let
          launcher = lib.escapeShellArg "${support}/Epic/EpicGamesLauncher/Saved/Config/MacEditor/GameUserSettings.ini";
          autoUpdateKey = "ue:[^:]+:UE_[0-9]+\\.[0-9]+_AutoUpdate";
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          if [[ -f ${launcher} ]] && grep -Eq ${lib.escapeShellArg "^(${autoUpdateKey})=False[[:space:]]*$"} ${launcher} \
            && ! /usr/bin/pgrep -qf ${lib.escapeShellArg "${lib.escapeRegex config.local.applications.epic.path}/Contents/MacOS/"}; then
            # shellcheck disable=SC2016
            run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?Rm)^(${autoUpdateKey})=False$"} '$1=True' ${launcher}
          fi
        '';
    };
}
