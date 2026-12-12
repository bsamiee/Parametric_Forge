{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.docker-buildx (
  finalAttrs: _: {
    version = "0.39.1";
    src = fetchFromGitHub {
      owner = "docker";
      repo = "buildx";
      tag = "v${finalAttrs.version}";
      hash = "sha256-IAPiRh+1/YvJFFmO+v3g9BmBH/nR9tA8AiCPnQifRhg=";
    };
    doInstallCheck = true;
  }
)
