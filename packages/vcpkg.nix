{
  makeBinaryWrapper,
  pkgs,
  stdenvNoCC,
}:
let

  # --- [VCPKG_TOOL] ---------------------------------------------------------------------

  unwrappedTool = stdenvNoCC.mkDerivation {
    pname = "vcpkg-tool-unwrapped";
    inherit (pkgs.vcpkg-tool) version;
    dontUnpack = true;
    preferLocalBuild = true;
    strictDeps = true;
    disallowedReferences = [ pkgs.vcpkg-tool ];
    installPhase = ''
      runHook preInstall
      install -Dm755 "${pkgs.vcpkg-tool}/bin/.vcpkg-wrapped" "$out/bin/vcpkg"
      runHook postInstall
    '';
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(pkgs.vcpkg.override {
  vcpkg-tool = unwrappedTool;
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
