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
    version = "1.3.0";
    src = fetchFromGitHub {
      owner = "cloudflare";
      repo = "cf";
      tag = "cf@${finalAttrs.version}";
      hash = "sha256-QxiH/jvo4ddzhzWVgrfpIzkppyBy1vnOQcHq3l4c/4Y=";
    };
    pnpmDeps = old.pnpmDeps.override { hash = "sha256-wRs2kKf+4ejDFRdo/fkWWHjcNbCBvN6L0O9d/n0sOtk="; };
    passthru.updateScript = nix-update-script {
      extraArgs = [
        "--version=unstable"
        "--version-regex=^cf@(.+)$"
      ];
    };
  }
)
