{
  fetchzip,
  lib,
  mkPackageOverride,
  # services.github-runners overrides the package with its nodeRuntimes option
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
      (old.postFixup or "")
      + lib.optionalString (lib.elem "node24" nodeRuntimes) ''
        rm "$out/lib/externals/node24"
        cp -r ${node} "$out/lib/externals/node24"
      '';
    meta = old.meta // {
      platforms = lib.filter (lib.hasSuffix "-linux") old.meta.platforms;
    };
  }
)
