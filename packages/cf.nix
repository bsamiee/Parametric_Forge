{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  nodejs,
  pkgs,
  pnpm_12,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride (pkgs.cf.override { inherit nodejs pnpm_12; }) (
  finalAttrs: old: {
    version = "1.4.0";
    src = fetchFromGitHub {
      owner = "cloudflare";
      repo = "cf";
      tag = "cf@${finalAttrs.version}";
      hash = "sha256-QbpMoLuZKcPGaRmuXNp6PYrjUlDretJgtbnynqiuXo4=";
    };
    pnpmDeps = old.pnpmDeps.override { hash = "sha256-xdfZQLHt/FsNoi4fC58f00Xzxo2c8S7PuKOgCo2E4Vc="; };
    passthru.updateScript = nix-update-script {
      extraArgs = [
        "--version=unstable"
        "--version-regex=^cf@(.+)$"
      ];
    };
  }
)
