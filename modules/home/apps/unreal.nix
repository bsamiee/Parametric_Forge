{ config, ... }:
let
  pin = config.local.manifest.pins.unreal-debugpy;
in
{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgs,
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

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        (
          engineBins
          |> lib.mapAttrs' (name: _: lib.nameValuePair "bin/${name}" (lib.getExe engineDispatcher))
          |> pkgs.linkFarm "unreal-engine-cli-bins"
        )
      ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file = {
        "Library/Application Support/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".source =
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
        "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEngine.ini".text =
          lib.generators.toINI { }
            {
              "/Script/PythonScriptPlugin.PythonScriptPluginSettings" = {
                bRemoteExecution = true;
                # pydevd's compiled tracer cannot load from a zip, so the wheel is unpacked
                "+AdditionalPaths" = ''(Path="${
                  pkgs.runCommand "unreal-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
                    unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
                  ''
                }")'';
              };
              "Core.Log" = {
                LogPython = "Verbose";
                LogPythonRemoteExecution = "Verbose";
                LogModelContextProtocol = "Verbose";
                LogRemoteControl = "Verbose";
              };
            };
        "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorPerProjectUserSettings.ini".text =
          lib.generators.toINI { } {
            "/Script/PythonScriptPlugin.PythonScriptPluginUserSettings" = {
              bDeveloperMode = true;
              TypeHintingMode = "TypeChecker";
            };
            "/Script/ModelContextProtocolEngine.ModelContextProtocolSettings".bAutoStartServer = true;
          };
        "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorSettings.ini".text =
          lib.generators.toINI { }
            {
              "/Script/UnrealEd.CrashReportsPrivacySettings".bSendUnattendedBugReports = false;
              "/Script/UnrealEd.AnalyticsPrivacySettings".bSendUsageData = false;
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
            && ! /usr/bin/pgrep -qf 'Epic Games Launcher\.app/Contents/MacOS/'; then
            # shellcheck disable=SC2016
            run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?Rm)^(${autoUpdateKey})=False$"} '$1=True' ${launcher}
          fi
        '';
    };
}
