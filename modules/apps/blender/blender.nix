{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.blender = {
    id = "org.blenderfoundation.blender";
    path = "/Applications/Blender.app";
    cask = "blender@daily";
    greedy = true;
    extensions = [ "blend" ];
    spotlightExclude = [ "Library/Application Support/Blender" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      unpackDebugpy,
      ...
    }:
    let

      # --- [PATHS]

      scripts = "${config.xdg.dataHome}/blender/scripts";
    in
    {

      # --- [DEFINITIONS]

      # Blender processes exiting without cleanup leave debug_endpoint.py records behind
      local.redeploy.cleaners = {
        blender-debug.reap."^([0-9]+)\\.(arming|stacks|listening|port)$" = {
          dirs = [ "blender-debug" ];
          when = ''! ps -p "''${BASH_REMATCH[1]}" >/dev/null'';
        };
        cycles = {
          unlessRunning = "Blender";
          prune.${"${config.xdg.cacheHome}/cycles"} = 60;
        };
      };

      # --- [BLENDER]

      home.sessionVariables.BLENDER_SYSTEM_SCRIPTS = scripts;

      # --- [SCRIPTS]

      home.file = {
        "${scripts}/modules/debugpy".source = "${unpackDebugpy "blender-debugpy"}/debugpy";
        "${scripts}/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
