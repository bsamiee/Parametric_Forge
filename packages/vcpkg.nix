{
  makeBinaryWrapper,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

(pkgs.vcpkg.override {
  vcpkg-tool = pkgs.vcpkg-tool.override { doWrap = false; };
  makeWrapper = makeBinaryWrapper;
}).overrideAttrs
  (
    finalAttrs: old: {
      preferLocalBuild = true;
      disallowedReferences = [ pkgs.vcpkg-tool ];
      passthru = (old.passthru or { }) // {
        root = "${finalAttrs.finalPackage}/share/vcpkg";
      };
      meta = old.meta // {
        hydraPlatforms = [ ];
      };
    }
  )
