{
  fetchurl,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.tart (
  finalAttrs: _: {
    version = "2.43.0";
    src = fetchurl {
      url = "https://github.com/openai/tart/releases/download/${finalAttrs.version}/tart.tar.gz";
      hash = "sha256-WBa8fXwpK+oSVaD2o5TTdlsH/ndu2JnPjo3kRZosFBE=";
    };
  }
)
