{
  fetchzip,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.traefik (
  finalAttrs: _: {
    version = "3.8.2";
    src = fetchzip {
      url = "https://github.com/traefik/traefik/releases/download/v${finalAttrs.version}/traefik-v${finalAttrs.version}.src.tar.gz";
      hash = "sha256-umd2qVFo2uai+j1Z2HXDFfDlO5H7HmHM+VIvsz+Vbss=";
      stripRoot = false;
    };
    vendorHash = "sha256-i3NYs6h+8LjBNbBIO/MEeqPcETyC1E5ovoJfNGBSOHs=";
  }
)
