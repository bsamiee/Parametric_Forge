{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
  pnpm_12,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.cf.override {
    nodejs = pkgs.nodejs_latest;
    inherit pnpm_12;
  })
  (
    finalAttrs: old: {
      version = "1.1.0";
      src = fetchFromGitHub {
        owner = "cloudflare";
        repo = "cf";
        tag = "cf@${finalAttrs.version}";
        hash = "sha256-jfNIYcQX8wjl95pFSoJY5glhzVMoSB6myfqDED9EnoM=";
      };
      pnpmDeps = old.pnpmDeps.override { hash = "sha256-/clbdYp+dHynmXmkH/6WWZYIYFU7O/53vUOql9ux+78="; };
      doInstallCheck = true;
      passthru.updateScript = nix-update-script {
        extraArgs = [
          "--version=unstable"
          "--version-regex=^cf@(.+)$"
        ];
      };
    }
  )
