{
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# Reuse cached upstream vcpkg-tool's unwrapped binary instead of recompiling vcpkg-tool locally
mkPackageOverride
  (pkgs.vcpkg.override {
    doWrap = false;
    makeWrapper = makeBinaryWrapper;
  })
  (
    finalAttrs: old: {
      preferLocalBuild = true;
      disallowedReferences = [ pkgs.vcpkg-tool ];
      postInstall = (old.postInstall or "") + ''
        install -Dm755 "${pkgs.vcpkg-tool}/bin/.vcpkg-wrapped" "$out/libexec/vcpkg"
        makeBinaryWrapper "$out/libexec/vcpkg" "$out/bin/vcpkg" \
          --set-default VCPKG_ROOT "$out/share/vcpkg"
      '';
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
      meta = old.meta // {
        hydraPlatforms = [ ];
      };
    }
  )
