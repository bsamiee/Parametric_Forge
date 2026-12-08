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
      registrations = "${support}/Epic/UnrealEngine/Install.ini";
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
        runtimeInputs = [
          pkgs.coreutils
          pkgs.crudini
          pkgs.jq
        ];
        text = ''
          shopt -s nullglob nocaseglob nocasematch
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
          project=""
          for arg in "$@"; do
            case "$arg" in
              -project=*.uproject) candidate=''${arg#*=} ;;
              -*) continue ;;
              *.uproject) candidate=$arg ;;
              *) continue ;;
            esac
            [[ -f $candidate ]] || { printf '%s: project file missing: %s\n' "$cmd" "$candidate" >&2; exit 2; }
            [[ -z $project || $project -ef $candidate ]] || { printf '%s: conflicting project arguments\n' "$cmd" >&2; exit 2; }
            project=$candidate
          done
          if [[ -z $project ]]; then
            folder=$PWD
            while :; do
              files=("$folder"/*.uproject)
              ((''${#files[@]} <= 1)) || { printf '%s: multiple project files in %s\n' "$cmd" "$folder" >&2; exit 2; }
              ((''${#files[@]})) && { project=''${files[0]}; break; }
              [[ $folder == / ]] && break
              folder=''${folder%/*}
              folder=''${folder:-/}
            done
          fi
          if [[ -n $project ]]; then
            project=$(realpath -- "$project")
            association=$(jq -r '.EngineAssociation | if type == "string" then . else "" end' "$project")
            association=''${association//\\//}
            engine=""
            case "$association" in
              "")
                # Native projects omit the association and live within the engine tree.
                folder=''${project%/*}
                while :; do
                  if [[ -d $folder/Engine/Binaries && -d $folder/Engine/Build ]]; then
                    engine=$folder
                    break
                  fi
                  [[ $folder == / ]] && break
                  folder=''${folder%/*}
                  folder=''${folder:-/}
                done
                ;;
              /*) engine=$association ;;
              */*) engine="''${project%/*}/$association" ;;
              *)
                if [[ -f ${lib.escapeShellArg engines} ]]; then
                  engine=$(jq -r --arg a "$association" '
                    first(.InstallationList[] | select(.AppName == "UE_\($a)") | .InstallLocation)
                    // empty
                  ' ${lib.escapeShellArg engines})
                fi
                if [[ -z $engine && -f ${lib.escapeShellArg registrations} ]]; then
                  engine=$(crudini --get ${lib.escapeShellArg registrations} Installations "$association" 2>/dev/null) || engine=""
                  if [[ $engine == \"* ]]; then
                    engine=$(jq -Rr 'fromjson' <<<"$engine")
                  fi
                fi
                ;;
            esac
            if [[ -z $engine || ! -d $engine/Engine/Binaries || ! -d $engine/Engine/Build ]]; then
              printf '%s: cannot resolve engine association %q in %s\n' "$cmd" "$association" "$project" >&2
              exit 2
            fi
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
                bEnableContentBrowserIntegration = true;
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
            run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?Rm)^(${autoUpdateKey})=False([ \\t]*)$"} '$1=True$2' ${launcher}
          fi
        '';
    };
}
