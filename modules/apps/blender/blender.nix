{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.blender = {
    id = "org.blenderfoundation.blender";
    path = "/Applications/Blender.app";
    cask = "blender@daily";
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
