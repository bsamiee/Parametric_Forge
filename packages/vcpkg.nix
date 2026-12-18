{
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.vcpkg.override {
    makeWrapper = makeBinaryWrapper;
    vcpkg-tool = (pkgs.vcpkg-tool.override { doWrap = false; }).overrideAttrs (old: {
      cmakeFlags = old.cmakeFlags ++ [ (lib.cmakeFeature "VCPKG_BASE_VERSION" old.version) ];
    });
  })
  (
    finalAttrs: _: {
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
    }
  )
