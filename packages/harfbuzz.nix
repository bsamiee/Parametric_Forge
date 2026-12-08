{
  fetchurl,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.harfbuzz.override {
    withVector = true;
    withRaster = true;
    withCairo = true;
    withIntrospection = false;
  })
  (
    finalAttrs: _old: {
      version = "15.2.0";
      src = fetchurl {
        url = "https://github.com/harfbuzz/harfbuzz/releases/download/${finalAttrs.version}/harfbuzz-${finalAttrs.version}.tar.xz";
        hash = "sha256-4uxJCQdEODzb59+AjBztqvugape+jcQhH+VGulhfEss=";
      };
      passthru.ciWeight = 8;
    }
  )
