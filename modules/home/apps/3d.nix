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
      inherit (config.local.theme) roles;

      unpackDebugpy =
        name: pin:
        pkgs.runCommand "${name}-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
          unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
        '';

      # --- [BLENDER]
      blenderDebugpyPath =
        if isDarwin then
          "${unpackDebugpy "blender" manifest.extensions.blender-modules.rows.debugpy}/debugpy"
        else
          "${pkgs.python313Packages.debugpy}/${pkgs.python313.sitePackages}/debugpy";
      blenderStartup = pkgs.linkFarm "blender-startup" [
        {
          name = "debug_endpoint.py";
          path = pkgs.writeText "debug_endpoint.py" ''
            """Registers Blender debugpy and faulthandler signal hooks."""

            import atexit
            import faulthandler
            import importlib
            import json
            import os
            from pathlib import Path
            import signal
            import sys
            import tempfile
            from typing import Protocol

            import bpy

            FOLDER = Path(tempfile.gettempdir()) / "blender-debug"
            RECORD = FOLDER / f"{os.getpid()}.json"
            STACKS = FOLDER / f"{os.getpid()}.stacks"


            class _Debugpy(Protocol):
                """Minimal debugpy interface returned by listen."""

                def wait_for_client(self) -> object:
                    """Blocks until a debugger client attaches."""
                    ...


            def record(**fields: object) -> None:
                """Writes process metadata and optional debugger fields to the session record."""
                RECORD.write_text(
                    json.dumps({"pid": os.getpid(), "argv": sys.argv, "background": bpy.app.background, **fields}),
                    encoding="utf-8",
                )


            def listen(port: int = 0) -> _Debugpy:
                """Starts a local debugpy listener with a compiled pydevd tracer."""
                sys.path[:0] = [path for path in bpy.utils.script_paths(subdir="modules") if path not in sys.path]
                import debugpy

                importlib.import_module("debugpy._vendored.force_pydevd")
                pydevd_sys_monitoring = importlib.import_module("_pydevd_sys_monitoring.pydevd_sys_monitoring")
                if not pydevd_sys_monitoring.start_monitoring.__module__.endswith("_cython"):
                    raise ImportError(
                        f"debugpy {debugpy.__version__} holds no compiled tracer for Python {sys.version_info.major}.{sys.version_info.minor}"
                    )
                debugpy.configure(subProcess=False)
                record(port=debugpy.listen(("127.0.0.1", port))[1])
                return debugpy


            def _ignore_usr2(*_args: object) -> None:
                pass


            def signalled(*_args: object) -> None:
                """Starts debugpy on the first SIGUSR2 signal."""
                if signal.signal(signal.SIGUSR2, _ignore_usr2) is signalled:
                    listen()


            def release() -> None:
                """Removes the per-process debug record and stack log on exit."""
                for path in (RECORD, STACKS):
                    path.unlink(missing_ok=True)


            def register() -> None:
                """Installs Blender crash-stack and on-demand debugpy handlers."""
                port = os.environ.pop("BLENDER_DEBUGPY_PORT", None)
                FOLDER.mkdir(parents=True, exist_ok=True)
                if signal.getsignal(signal.SIGUSR2) is signal.SIG_DFL:
                    stacks = STACKS.open("w", encoding="utf-8")
                    faulthandler.register(signal.SIGUSR1, file=stacks, all_threads=True, chain=False)
                    if not bpy.app.background:
                        faulthandler.enable(file=stacks, all_threads=True)
                    signal.signal(signal.SIGUSR2, _ignore_usr2 if port else signalled)
                    atexit.register(release)
                    record()
                if port:
                    listen(int(port)).wait_for_client()
          '';
        }
        {
          name = "developer_preferences.py";
          path = pkgs.writeText "developer_preferences.py" ''
            """Enables Blender developer UI and supported experimental flags."""

            import bpy

            _EXPERIMENTAL_FLAGS = (
                "use_new_curves_tools",
                "use_3d_texture_paint",
                "use_extended_asset_browser",
                "use_shader_node_previews",
                "use_extensions_debug",
                "show_asset_debug_info",
                "use_cycles_debug",
                "use_eevee_debug",
                "use_viewport_debug",
            )


            def register() -> None:
                """Applies developer and experimental preferences when present."""
                preferences = bpy.context.preferences
                preferences.view.show_developer_ui = True
                preferences.view.show_tooltips_python = True
                preferences.filepaths.use_scripts_auto_execute = True
                experimental = preferences.experimental
                for name in _EXPERIMENTAL_FLAGS:
                    if hasattr(experimental, name):
                        setattr(experimental, name, True)
          '';
        }
      ];

      # --- [F3D]
      f3dConfig = (pkgs.formats.json { }).generate "f3d-config.json" [
        {
          options = {
            background-color = roles.surface.base.hex;
            grid-color = roles.text.subtle.hex;
            backdrop-color = roles.surface.surface.hex;
            font-color = roles.text.primary.hex;
            ambient-occlusion = true;
            grid-absolute = true;
          };
        }
        {
          match-type = "glob";
          match = "*.{stl,obj,ply,step,stp,iges,igs,3ds,fbx}";
          options = {
            up = "+Z";
            edges = true;
          };
        }
        {
          match-type = "glob";
          match = "*.{glb,gltf,usd,usda,usdc,usdz}";
          options = {
            raytracing = true;
            raytracing-denoise = true;
            raytracing-samples = 4;
          };
        }
      ];

      # --- [UNREAL_ENGINE_DARWIN]
      unrealConfig =
        let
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
        {
          home = {
            packages = [ engineCli ];

            file = {
              "Library/Application Support/f3d/config.json".source = f3dConfig;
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
    in
    lib.mkMerge [
      {
        xdg = {
          dataFile = {
            "blender/scripts/modules/debugpy".source = blenderDebugpyPath;
            "blender/scripts/startup".source = blenderStartup;
          };
          configFile."f3d/config.json".source = f3dConfig;
        };
      }
      (lib.mkIf isDarwin unrealConfig)
    ];
}
