{
  fetchurl,
  lib,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride
  (pkgs.harfbuzz.override {
    withVector = true;
    withRaster = true;
    withCairo = true;
    withGPU = true;
    withIntrospection = false;
  })
  (
    finalAttrs: old: {
      version = "15.2.0";
      src = fetchurl {
        url = "https://github.com/harfbuzz/harfbuzz/releases/download/${finalAttrs.version}/harfbuzz-${finalAttrs.version}.tar.xz";
        hash = "sha256-4uxJCQdEODzb59+AjBztqvugape+jcQhH+VGulhfEss=";
      };
      mesonFlags = map (builtins.replaceStrings [ "-Dgraphite=" ] [ "-Dgraphite2=" ]) old.mesonFlags ++ [
        (lib.mesonBool "experimental_api" true)
      ];
      meta = old.meta // {
        outputsToInstall = [
          "out"
          finalAttrs.outputBin
        ];
        pkgConfigModules = old.meta.pkgConfigModules ++ [ "harfbuzz-gpu" ];
        platforms = lib.platforms.darwin;
      };
    }
  )
