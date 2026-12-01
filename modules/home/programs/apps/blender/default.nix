{pkgs, ...}: let
  pin = (import ../../../../../overlays/manifest.nix).extensions.blender-modules.rows.debugpy;
  debugpy = pkgs.runCommand "blender-debugpy-${pin.version}" {nativeBuildInputs = [pkgs.unzip];} ''
    unzip -q ${pkgs.fetchurl {inherit (pin) url hash;}} 'debugpy/*' -d "$out"
  '';
  startup = pkgs.linkFarm "blender-startup" [
    {
      name = "debug_endpoint.py";
      path = pkgs.writeText "debug_endpoint.py" ''
        import atexit
        import faulthandler
        import json
        import os
        from pathlib import Path
        import signal
        import sys
        import tempfile

        import bpy

        FOLDER = Path(tempfile.gettempdir()) / "blender-debug"
        RECORD = FOLDER / f"{os.getpid()}.json"
        STACKS = FOLDER / f"{os.getpid()}.stacks"


        def record(**fields):
            RECORD.write_text(json.dumps({"pid": os.getpid(), "argv": sys.argv, "background": bpy.app.background, **fields}))


        def listen(port=0):
            sys.path[:0] = [path for path in bpy.utils.script_paths(subdir="modules") if path not in sys.path]
            written, sys.dont_write_bytecode = sys.dont_write_bytecode, True
            try:
                import debugpy
                import debugpy._vendored.force_pydevd
                from _pydevd_sys_monitoring import pydevd_sys_monitoring
            finally:
                sys.dont_write_bytecode = written
            if not pydevd_sys_monitoring.start_monitoring.__module__.endswith("_cython"):
                raise ImportError(f"debugpy {debugpy.__version__} holds no compiled tracer for Python {sys.version_info.major}.{sys.version_info.minor}")
            debugpy.configure(python="${pkgs.python313}/bin/python3.13", subProcess=False)
            record(port=debugpy.listen(("127.0.0.1", port))[1])
            return debugpy


        def signalled(*_):
            if signal.signal(signal.SIGUSR2, signal.SIG_IGN) is signalled:
                listen()


        def release():
            for path in (RECORD, STACKS):
                path.unlink(missing_ok=True)


        def register():
            FOLDER.mkdir(parents=True, exist_ok=True)
            if not RECORD.exists():
                stacks = STACKS.open("w")
                faulthandler.register(signal.SIGUSR1, file=stacks, all_threads=True, chain=False)
                if not bpy.app.background:
                    faulthandler.enable(file=stacks, all_threads=True)
                signal.signal(signal.SIGUSR2, signalled)
                atexit.register(release)
                record()
            if port := os.environ.pop("BLENDER_DEBUGPY_PORT", None):
                listen(int(port)).wait_for_client()
      '';
    }
    {
      name = "developer_preferences.py";
      path = pkgs.writeText "developer_preferences.py" ''
        import bpy


        def register():
            preferences = bpy.context.preferences
            preferences.view.show_developer_ui = True
            preferences.view.show_tooltips_python = True
            preferences.filepaths.use_scripts_auto_execute = True
            experimental = preferences.experimental
            for name in ("use_new_curves_tools", "use_3d_texture_paint", "use_extended_asset_browser", "use_shader_node_previews", "use_extensions_debug", "show_asset_debug_info", "use_cycles_debug", "use_eevee_debug", "use_viewport_debug"):
                setattr(experimental, name, True)
      '';
    }
  ];
in {
  xdg.dataFile = {
    "blender/scripts/modules/debugpy".source = "${debugpy}/debugpy";
    "blender/scripts/startup".source = startup;
  };
}
