{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.blender = {
    id = "org.blenderfoundation.blender";
    path = "/Applications/Blender.app";
    cask = "blender@daily";
    extensions = [ "blend" ];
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

      local.redeploy.cleaners = {
        blender-debug.reap."^([0-9]+)\\.(arming|stacks|listening|port)$" = {
          dirs = [ "blender-debug" ];
          when = "[[ ! -v alive[\${BASH_REMATCH[1]}] ]]";
        };
        blender-cache = {
          unlessRunning = "Blender";
          prune = {
            "${config.xdg.cacheHome}/cycles" = 60;
            "${config.home.homeDirectory}/.thumbnails" = 60;
          };
        };
      };

      # --- [BLENDER]

      home.sessionVariables.BLENDER_SYSTEM_SCRIPTS = "${scripts}/python:${scripts}";

      # --- [SCRIPTS]

      home.file = {
        "${scripts}/python/modules".source = unpackDebugpy "blender-debugpy";
        "${scripts}/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
