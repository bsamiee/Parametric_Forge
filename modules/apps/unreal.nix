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

      # --- [PATHS] ----------------------------------------------------------------------

      support = "${config.home.homeDirectory}/Library/Application Support";
      launcherPath = "${support}/Epic/EpicGamesLauncher/Saved/Config/MacEditor/GameUserSettings.ini";
      autoUpdateKey = "ue:[^:]+:UE_[0-9]+\\.[0-9]+_AutoUpdate";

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
        runtimeInputs = [ pkgs.jq ];
        text = ''
          shopt -s nullglob nocaseglob nocasematch
          enable -f realpath realpath
          read_ini_key() {
            local file=$1 section=$2 key=$3 line cur="" k v
            REPLY=""
            while IFS= read -r line || [[ -n $line ]]; do
              line=''${line%$'\r'}
              if [[ $line =~ ^[[:space:]]*([#;]|$) ]]; then
                continue
              fi
              if [[ $line =~ ^[[:space:]]*\[([^]]+)\][[:space:]]*$ ]]; then
                cur=''${BASH_REMATCH[1]}
                cur=''${cur#"''${cur%%[![:space:]]*}"}
                cur=''${cur%"''${cur##*[![:space:]]}"}
                continue
              fi
              [[ $cur == "$section" && $line == *=* ]] || continue
              k=''${line%%=*}
              v=''${line#*=}
              k=''${k#"''${k%%[![:space:]]*}"}
              k=''${k%"''${k##*[![:space:]]}"}
              [[ $k == "$key" ]] || continue
              v=''${v#"''${v%%[![:space:]]*}"}
              v=''${v%"''${v##*[![:space:]]}"}
              REPLY=$v
              return 0
            done <"$file"
            return 1
          }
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
            project=''${ realpath -- "$project"; }
            association=''${ jq -r '.EngineAssociation | if type == "string" then . else "" end' "$project"; }
            association=''${association//\\//}
            engine=""
            case "$association" in
              "")
                # Native projects omit the association and live within the engine tree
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
                  engine=''${ jq -r --arg a "$association" '
                    first(.InstallationList[] | select(.AppName == "UE_\($a)") | .InstallLocation)
                    // empty
                  ' ${lib.escapeShellArg engines}; }
                fi
                if [[ -z $engine && -f ${lib.escapeShellArg registrations} ]]; then
                  if read_ini_key ${lib.escapeShellArg registrations} Installations "$association"; then
                    engine=$REPLY
                  fi
                  if [[ $engine == \"* ]]; then
                    engine=''${ jq -Rr 'fromjson' <<<"$engine"; }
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

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.activationStamps.setUnrealEngineAutoUpdate.paths = [ (lib.escapeShellArg launcherPath) ];
      home.activation.setUnrealEngineAutoUpdate = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
        launcher=${lib.escapeShellArg launcherPath}
        if [[ -f $launcher ]]; then
          if /usr/bin/pgrep -qf ${lib.escapeShellArg "${lib.escapeRegex config.local.applications.epic.path}/Contents/MacOS/"}; then
            _stamp_write=0
          elif grep -Eq ${lib.escapeShellArg "^(${autoUpdateKey})=False[[:space:]]*$"} "$launcher"; then
            # shellcheck disable=SC2016
            run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?Rm)^(${autoUpdateKey})=False([ \\t]*)$"} '$1=True$2' "$launcher"
          fi
        else
          _stamp_write=0
        fi
      '';
    };
}
