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
  caBundle = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
  runtimeTools = [
    pkgs.bzip2
    pkgs.curl
    pkgs.git
    pkgs.gnutar
    pkgs.gzip
    pkgs.openssh
    pkgs.unzip
    pkgs.xz
    pkgs.zip
    pkgs.zstd
  ];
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
          --set-default SSL_CERT_FILE "${caBundle}" \
          --set-default CURL_CA_BUNDLE "${caBundle}" \
          --suffix PATH : ${lib.makeBinPath runtimeTools}
      '';
      passthru.root = "${finalAttrs.finalPackage}/share/vcpkg";
    }
  )
