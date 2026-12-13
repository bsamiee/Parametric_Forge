{
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.vcpkg.override {
    vcpkg-tool = pkgs.vcpkg-tool.override { doWrap = false; };
    makeWrapper = makeBinaryWrapper;
  })
  (
    finalAttrs: old: {
      preferLocalBuild = true;
      disallowedReferences = [ pkgs.vcpkg-tool ];
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
      meta = old.meta // {
        hydraPlatforms = [ ];
      };
    }
  )
