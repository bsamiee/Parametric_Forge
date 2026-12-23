{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.cmake (old: {
  version = "4.5.20261223";
  src = fetchFromGitHub {
    owner = "Kitware";
    repo = "CMake";
    rev = "5ce06519b024220d5758f6aaebe4203ec555cd53";
    hash = "sha256-azyxkLJtuox0m0v7w8DwT2AuPBTA9v3pHti6gFOzoF8=";
  };
  patches = [ ];
  postPatch = ''
    substituteInPlace Utilities/std/cmext/string_view \
      --replace-fail 'operator"" _s' 'operator""_s'
    substituteInPlace Modules/Internal/CMakeOBJCXXLinkerInformation.cmake \
      --replace-fail 'COMPILER_LINKER_ID}-C' 'COMPILER_LINKER_ID}-OBJCXX'
  '';
  preConfigure = ''
    prependToVar configureFlags "--parallel=$NIX_BUILD_CORES" "CC=$CC_FOR_BUILD" "CXX=$CXX_FOR_BUILD"
  '';
  configureFlags = old.configureFlags ++ [ (lib.cmakeBool "BUILD_TESTING" false) ];
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
})
