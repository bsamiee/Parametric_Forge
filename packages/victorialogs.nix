{
  fetchFromGitHub,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.victorialogs (finalAttrs: {
  version = "1.56.0";
  src = fetchFromGitHub {
    owner = "VictoriaMetrics";
    repo = "VictoriaLogs";
    tag = "v${finalAttrs.version}";
    hash = "sha256-4yBhcs7WHhTcRWJwmtVpTdCLAEnoaXpdFKNal783xxo=";
  };
})
