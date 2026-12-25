{
  fetchFromGitHub,
  lib,
  nix-update-script,
  rustPlatform,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

rustPlatform.buildRustPackage (finalAttrs: {
  pname = "fontheight-cli";
  version = "0.1.3";
  src = fetchFromGitHub {
    owner = "googlefonts";
    repo = "fontheight";
    tag = "fontheight-cli-v${finalAttrs.version}";
    hash = "sha256-VEbAOTB5404V89fxXsJ0lntptNPBgiEX3pKLjydx87U=";
  };
  cargoHash = "sha256-T7IsSAnnCe6KvfoeYaqFkk+TsLEX2pUOjYi5Jdw50fw=";
  buildAndTestSubdir = "cli";
  env.STATIC_LANG_WORD_LISTS_LOCAL = "1";
  doCheck = false;
  passthru.updateScript = nix-update-script {
    extraArgs = [ "--version-regex=^fontheight-cli-v([0-9.]+)$" ];
  };
  meta = {
    description = "Vertical extents a font reaches on shaped words of each language";
    homepage = "https://github.com/googlefonts/fontheight";
    mainProgram = "fontheight";
    platforms = lib.platforms.darwin;
  };
})
