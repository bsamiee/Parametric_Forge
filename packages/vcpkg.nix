{
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# vcpkg-tool reports and writes into SBOMs the release VCPKG_BASE_VERSION states, which nixpkgs leaves at a development
# placeholder; shells set the cache folders the unwrapped tool reads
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
