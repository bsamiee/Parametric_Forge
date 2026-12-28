{
  fetchFromGitHub,
  lib,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:
let
  applicablePatches = [
    "nixpkgs-cmake-prefix-path.patch"
    "add-nixpkgs-libc-paths.patch"
  ];
in

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.cmake (old: {
  version = "4.5.20261223";
  src = fetchFromGitHub {
    owner = "Kitware";
    repo = "CMake";
    rev = "5ce06519b024220d5758f6aaebe4203ec555cd53";
    hash = "sha256-azyxkLJtuox0m0v7w8DwT2AuPBTA9v3pHti6gFOzoF8=";
  };
  patches = lib.filter (
    patch: lib.any (name: lib.hasSuffix name (toString patch)) applicablePatches
  ) (old.patches or [ ]);
  postPatch = old.postPatch or "" + ''
    substituteInPlace Utilities/std/cmext/string_view \
      --replace-fail 'operator"" _s' 'operator""_s'
    substituteInPlace Modules/Internal/CMakeOBJCXXLinkerInformation.cmake \
      --replace-fail 'COMPILER_LINKER_ID}-C' 'COMPILER_LINKER_ID}-OBJCXX'
    substituteInPlace Source/cmSbomBuilder.cxx \
      --replace-fail '#include "cmTargetTypes.h"' $'#include "cmTargetTypes.h"\n#include "cmTimestamp.h"' \
      --replace-fail 'cmSystemTools::GetCurrentDateTime("%FT%TZ")' 'cmTimestamp{}.CurrentTime("%Y-%m-%dT%H:%M:%SZ", true)'
  '';
  configureFlags = old.configureFlags ++ [ (lib.cmakeBool "BUILD_TESTING" false) ];
  passthru.updateScript = nix-update-script { extraArgs = [ "--version=branch" ]; };
})
