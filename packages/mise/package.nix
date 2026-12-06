{
  darwin,
  fetchFromGitHub,
  lib,
  pkgs,
  stdenv,
}:
pkgs.mise.overrideAttrs (
  finalAttrs: old: {
    version = "2026.12.2";
    src = fetchFromGitHub {
      owner = "jdx";
      repo = "mise";
      tag = "v${finalAttrs.version}";
      hash = "sha256-p3X7UW/d4jzUqgce7XdpAU6GCRr/18uujXYFqkkJ+Ng=";
    };
    cargoHash = "sha256-2KtJQ5Jwt+zVUZuMcaljDJuKPApiOlTpyftCDRJ7HWE=";
    cargoBuildType = "serious";
    env = (old.env or { }) // {
      CARGO_PROFILE_SERIOUS_LTO = "thin";
    };
    cargoBuildNoDefaultFeatures = true;
    cargoBuildFeatures = [
      "rustls-native-roots"
      "self_update"
      "vfox/vendored-lua"
    ];
    postPatch = lib.optionalString stdenv.hostPlatform.isDarwin ''
      substituteInPlace ./crates/mise-system/build.rs \
        --replace-fail 'Command::new("/usr/bin/codesign")' 'Command::new("${lib.getExe' darwin.sigtool "codesign"}")' \
        --replace-fail 'let signed = codesign.arg(&app).output()?;' \
          'fs::create_dir_all(contents.join("_CodeSignature"))?; fs::write(contents.join("_CodeSignature/CodeResources"), b"")?; let signed = codesign.arg(&output).output()?;'
    '';
    patches = [
      ./activate-data-touch.patch
      ./trusted-path-no-record.patch
      ./shims-keep-path-order.patch
    ];
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ "--version-regex=^v([0-9]+\\.[0-9]+\\.[0-9]+)$" ];
    };
  }
)
