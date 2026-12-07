{ config, ... }:
let
  pin = config.local.manifest.pins.debugpy;
in
{
  flake.modules.homeManager.media =
    { lib, pkgs, ... }:
    {

      # --- [SCRIPTS] --------------------------------------------------------------------

      xdg.dataFile = {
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
