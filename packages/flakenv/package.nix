{
  angrr,
  bashInteractive,
  craneLib,
  direnv,
  gitMinimal,
  lib,
  nixVersions,
}:
let

  # --- [CRANE] --------------------------------------------------------------------------

  manifest = (lib.importTOML ./Cargo.toml).package;
  sourceOf =
    extra:
    lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions (
        [
          ./Cargo.toml
          ./Cargo.lock
          (lib.fileset.fileFilter (file: file.hasExt "rs") ./src)
        ]
        ++ extra
      );
    };
  buildSrc = sourceOf [ ];
  checkSrc = sourceOf [ ./tests ];

  cargoVendorDir = craneLib.vendorCargoDeps { src = buildSrc; };

  commonArgs = {
    pname = manifest.name;
    inherit (manifest) version;
    src = buildSrc;
    inherit cargoVendorDir;
    strictDeps = true;
    # Constant across buildDepsOnly/buildPackage/clippy/test on Darwin & Linux (never $NIX_BUILD_TOP)
    CARGO_BUILD_RUSTFLAGS = "--remap-path-prefix=${cargoVendorDir}=/vendor";
  };
  cargoArtifacts = craneLib.buildDepsOnly commonArgs;
in

# --- [PACKAGE] --------------------------------------------------------------------------

craneLib.buildPackage (
  commonArgs
  // {
    inherit cargoArtifacts;
    doCheck = false;
    env = {
      FLAKENV_ANGRR_BIN = lib.getExe angrr;
      FLAKENV_BASH_BIN = lib.getExe bashInteractive;
      FLAKENV_DIRENV_BIN = lib.getExe direnv;
      FLAKENV_GIT_BIN = lib.getExe gitMinimal;
      FLAKENV_NIX_BIN = lib.getExe nixVersions.latest;
    };
    passthru = {
      inherit cargoArtifacts;
      tests = {
        clippy = craneLib.cargoClippy (
          commonArgs
          // {
            inherit cargoArtifacts;
            src = checkSrc;
            doInstallCargoArtifacts = false;
            cargoClippyExtraArgs = "--all-targets -- -D warnings";
          }
        );
        test = craneLib.cargoTest (
          commonArgs
          // {
            inherit cargoArtifacts;
            src = checkSrc;
            nativeCheckInputs = [ bashInteractive ];
            doInstallCargoArtifacts = false;
          }
        );
      };
    };
    meta = {
      description = "Zero-.envrc pure-Nix project environment router and cache engine";
      mainProgram = "flakenv";
      license = lib.getLicenseFromSpdxId manifest.license;
      platforms = lib.platforms.unix;
    };
  }
)
