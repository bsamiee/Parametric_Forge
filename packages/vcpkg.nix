{
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
}:
let
  tool = pkgs.vcpkg-tool-unwrapped.overrideAttrs (old: {
    cmakeFlags = old.cmakeFlags ++ [ (lib.cmakeFeature "VCPKG_BASE_VERSION" old.version) ];
  });
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.vcpkg.override {
    doWrap = false;
    makeWrapper = makeBinaryWrapper;
  })
  (
    finalAttrs: _: {
      postInstall = ''
        makeWrapper ${lib.getExe tool} "$out/bin/vcpkg" \
          --set-default VCPKG_ROOT "$out/share/vcpkg" \
          --suffix PATH : ${
            lib.makeBinPath [
              pkgs.unzip
              pkgs.zip
            ]
          }
      '';
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
    }
  )
