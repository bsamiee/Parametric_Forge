{ config, ... }:
let
  pin = config.local.manifest.extensions.blender-modules.rows.debugpy;
in
{
  flake.modules.homeManager.media =
    { lib, pkgs, ... }:
    {
      # --- [SCRIPTS] --------------------------------------------------------------------
      xdg.dataFile = {
        # The wheel's compiled pydevd tracer cannot load from a zip, so the package is unpacked.
        "blender/scripts/modules/debugpy".source = "${
          pkgs.runCommand "blender-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
            unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
          ''
        }/debugpy";
        "blender/scripts/startup".source = lib.fileset.toSource {
          root = ./.;
          fileset = lib.fileset.fileFilter (file: file.hasExt "py") ./.;
        };
      };
    };
}
