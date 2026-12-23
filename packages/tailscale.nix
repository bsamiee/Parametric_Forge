{
  fetchFromGitHub,
  mkPackageOverride,
  nix-update-script,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.tailscale (
  finalAttrs: _: {
    version = "1.106.8";
    src = fetchFromGitHub {
      owner = "tailscale";
      repo = "tailscale";
      tag = "v${finalAttrs.version}";
      hash = "sha256-/M0xsefvZxaKmPYBHEoh1jFwvmLpoHulEYd+gaVewlE=";
    };
    vendorHash = "sha256-PDsbDN69ydj47TglvkmNDVDIqYGZP3FRLUtTd4ou+kk=";
    passthru.updateScript = nix-update-script { extraArgs = [ "--version-regex=^v([0-9.]+)$" ]; };
  }
)
