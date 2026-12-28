{
  lib,
  fetchFromGitea,
  pins,
  runCommand,
}:
let
  inherit (pins.blender-daily-linux) version checkout;
in

# --- [PACKAGE] --------------------------------------------------------------------------

runCommand "blender-ext-${version}"
  {
    inherit version;
    passthru.buildHash = lib.last (lib.splitString "." version);
    meta.mainProgram = "blender_ext.py";
  }
  ''
    install -Dm755 ${fetchFromGitea checkout}/scripts/addons_core/bl_pkg/cli/blender_ext.py "$out/bin/blender_ext.py"
  ''
