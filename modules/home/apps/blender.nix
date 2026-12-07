{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.media =
    { pkgs, ... }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      unpackDebugpy =
        name: pin:
        pkgs.runCommand "${name}-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
          unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
        '';

      # --- [DEBUGPY] --------------------------------------------------------------------
      blenderDebugpyPath =
        if isDarwin then
          "${unpackDebugpy "blender" manifest.extensions.blender-modules.rows.debugpy}/debugpy"
        else
          "${pkgs.python313Packages.debugpy}/${pkgs.python313.sitePackages}/debugpy";

      # --- [STARTUP_SCRIPTS] ------------------------------------------------------------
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
    in
    {
      xdg.dataFile = {
        "blender/scripts/modules/debugpy".source = blenderDebugpyPath;
        "blender/scripts/startup".source = blenderStartup;
      };
    };
}
