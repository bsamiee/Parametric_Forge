{
  fetchzip,
  lib,
  mkPackageOverride,
  nodeRuntimes ? [ "node24" ],
  pins,
  pkgs,
  stdenv,
}:
let

  # --- [NODE] ---------------------------------------------------------------------------

  # Container jobs mount the externals into the job container, where a /nix/store link dangles
  node = fetchzip {
    inherit (pins.github-runner-node24.assets.${stdenv.hostPlatform.system}) url hash;
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.github-runner.override { inherit nodeRuntimes; }) (
  _: old: {
    # After fixup, so strip, patchelf, and patchShebangs leave the container's Node build untouched
    postFixup =
      old.postFixup or ""
      + lib.optionalString (lib.elem "node24" nodeRuntimes) ''
        rm "$out/lib/externals/node24"
        cp -r ${node} "$out/lib/externals/node24"
      '';
    passthru = {
      ciWeight = 6;
      tripwire = {
        stillNeeded = pkgs.github-runner.version == "2.338.2";
        reason = "check github-runner node24 fix on version > 2.338.2";
      };
    };
    meta = old.meta // {
      platforms = lib.filter (lib.hasSuffix "-linux") old.meta.platforms;
    };
  }
)
