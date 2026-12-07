{ config, ... }:
let
  inherit (config.local) manifest;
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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      unpackDebugpy =
        name: pin:
        pkgs.runCommand "${name}-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
          unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
        '';

      # --- [ENGINE_CLI] -----------------------------------------------------------------
      launcherSettings = "${config.home.homeDirectory}/Library/Application Support/Epic/EpicGamesLauncher/Saved/Config/MacEditor/GameUserSettings.ini";
      autoUpdateKey = "ue:[^:]+:UE_[0-9]+\\.[0-9]+_AutoUpdate";
      engines = "${config.home.homeDirectory}/Library/Application Support/Epic/UnrealEngineLauncher/LauncherInstalled.dat";
      newestEngine = ''[.InstallationList[] | select(.AppName | test("^UE_[0-9]+[.][0-9]+$"))] | max_by(.AppName[3:] | split(".") | map(tonumber)) // error("\($e) lists no UE_<major>.<minor> engine") | .InstallLocation'';
      unrealDebugpy = unpackDebugpy "unreal" manifest.extensions.unreal-modules.rows.debugpy;
      toUnrealINI = lib.generators.toINI {
        mkKeyValue = lib.generators.mkKeyValueDefault {
          mkValueString =
            v:
            if builtins.isBool v then
              (if v then "True" else "False")
            else
              lib.generators.mkValueStringDefault { } v;
        } "=";
      };
      engineBins = {
        UnrealPak = "Binaries/Mac/UnrealPak";
        UnrealEditor-Cmd = "Binaries/Mac/UnrealEditor-Cmd";
        "UnrealEditor-Mac-DebugGame-Cmd" = "Binaries/Mac/UnrealEditor-Mac-DebugGame-Cmd";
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
            engine=''${ jq -r --arg e ${lib.escapeShellArg engines} ${lib.escapeShellArg newestEngine} ${lib.escapeShellArg engines}; }
          fi
          exec "$engine/Engine/$rel" "$@"
        '';
      };
      engineCli =
        engineBins
        |> lib.mapAttrs' (name: _: lib.nameValuePair "bin/${name}" (lib.getExe engineDispatcher))
        |> pkgs.linkFarm "unreal-engine-cli-bins";
    in
    lib.mkIf isDarwin {
      home = {
        packages = [ engineCli ];

        file = {
          "Library/Application Support/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".text = ''
            <?xml version="1.0" encoding="utf-8" ?>
            <Configuration xmlns="https://www.unrealengine.com/BuildConfiguration">
              <BuildConfiguration>
                <bAllowUBAExecutor>false</bAllowUBAExecutor>
                <bUseDSYMFiles>true</bUseDSYMFiles>
              </BuildConfiguration>
            </Configuration>
          '';
          "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEngine.ini".text = toUnrealINI {
            "/Script/PythonScriptPlugin.PythonScriptPluginSettings" = {
              bRemoteExecution = true;
              "+AdditionalPaths" = ''(Path="${unrealDebugpy}")'';
            };
            "Core.Log" = {
              LogPython = "Verbose";
              LogPythonRemoteExecution = "Verbose";
              LogModelContextProtocol = "Verbose";
              LogRemoteControl = "Verbose";
            };
          };
          "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorPerProjectUserSettings.ini".text =
            toUnrealINI {
              "/Script/PythonScriptPlugin.PythonScriptPluginUserSettings" = {
                bDeveloperMode = true;
                TypeHintingMode = "TypeChecker";
              };
              "/Script/ModelContextProtocolEngine.ModelContextProtocolSettings" = {
                bAutoStartServer = true;
              };
            };
          "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorSettings.ini".text =
            toUnrealINI
              {
                "/Script/UnrealEd.CrashReportsPrivacySettings" = {
                  bSendUnattendedBugReports = false;
                };
                "/Script/UnrealEd.AnalyticsPrivacySettings" = {
                  bSendUsageData = false;
                };
              };
        };

        activation.setUnrealEngineAutoUpdate = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          launcher=${lib.escapeShellArg launcherSettings}
          _re=$'\n'"(${autoUpdateKey})=False"$'\r?\n'
          if [[ -f $launcher && $'\n'"$(<"$launcher")"$'\n' =~ $_re ]] && ! /usr/bin/pgrep -qf 'Epic Games Launcher\.app/Contents/MacOS/'; then
            # shellcheck disable=SC2016
            run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?Rm)^(${autoUpdateKey})=False$"} '$1=True' "$launcher"
          fi
        '';
      };
    };
}
