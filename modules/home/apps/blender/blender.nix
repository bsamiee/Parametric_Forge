{ config, ... }:
let
  pin = config.local.manifest.pins.debugpy;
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

      scripts = "${config.xdg.dataHome}/blender/scripts";
    in
    {

      # --- [BLENDER] --------------------------------------------------------------------

      home.sessionVariables.BLENDER_SYSTEM_SCRIPTS = scripts;

      # --- [SCRIPTS] --------------------------------------------------------------------

      home.file = {
        "${scripts}/modules/debugpy".source = "${
          pkgs.runCommand "blender-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
          ''
        }/debugpy";
        "${scripts}/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
