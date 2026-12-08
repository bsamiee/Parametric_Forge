{
  fetchurl,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

# Keeps nixpkgs' setup hook and patches over the current Kitware release
mkPackageOverride pkgs.cmake (
  finalAttrs: _: {
    version = "4.5.1";
    src = fetchurl {
      url = "https://cmake.org/files/v${pkgs.lib.versions.majorMinor finalAttrs.version}/cmake-${finalAttrs.version}.tar.gz";
      hash = "sha256-p5vzPL4FaG/fecK7vP5ejmKtFtPVQPpzfL7f7tQftp4=";
    };
  }
)
