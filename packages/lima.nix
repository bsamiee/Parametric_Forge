{
  fetchFromGitHub,
  lib,
  makeBinaryWrapper,
  mkPackageOverride,
  pkgs,
  withQemu ? false,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.lima.override (
    {
      makeWrapper = makeBinaryWrapper;
    }
    // lib.optionalAttrs (!withQemu) {
      qemu = pkgs.emptyDirectory;
    }
  ))
  (
    finalAttrs: old: {
      version = "2.3.1";
      src = fetchFromGitHub {
        owner = "lima-vm";
        repo = "lima";
        tag = "v${finalAttrs.version}";
        hash = "sha256-dJkC78hI5yEP2iFmgymINIW/H8desKLSVAo0D3Iy8Bc=";
      };
      vendorHash = "sha256-+GxnEeXxPessXyYPTgDdR1rTM85opfPFuEH2BHD9dmI=";
      inherit (old) doInstallCheck;
      patches = (old.patches or [ ]) ++ [ ./lima-gvproxy.patch ];
      passthru.tripwire = {
        stillNeeded = lib.versionOlder pkgs.lima.version finalAttrs.version;
        reason = "use the nixpkgs Lima source and review the FD callback patch against it";
      };
      meta = old.meta // {
        changelog = "https://github.com/lima-vm/lima/releases/tag/v${finalAttrs.version}";
        platforms = lib.platforms.darwin;
      };
    }
  )
