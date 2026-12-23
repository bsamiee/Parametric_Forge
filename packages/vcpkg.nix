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
    vcpkg-tool = pkgs.vcpkg-tool-unwrapped.overrideAttrs (old: {
      cmakeFlags = old.cmakeFlags ++ [ (lib.cmakeFeature "VCPKG_BASE_VERSION" old.version) ];
    });
  })
  (
    finalAttrs: _: {
      postInstall = ''
        wrapProgram "$out/bin/vcpkg" --suffix PATH : ${
          lib.makeBinPath [
            pkgs.unzip
            pkgs.zip
          ]
        }
      '';
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
    }
  )
