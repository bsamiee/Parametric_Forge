{
  fetchpatch2,
  mkPackageOverride,
  pkgs,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPackageOverride pkgs.fontforge (
  _: old: {
    patches = old.patches ++ [
      (fetchpatch2 {
        name = "plugin-manager-importlib.patch";
        url = "https://github.com/fontforge/fontforge/commit/fbc4114e1af657b0889f78d24f70c4d56937d189.patch?full_index=1";
        hash = "sha256-3vDsbNHBchOq3pSalCQXEL4lecMal8GU+s0vcnWbA8I=";
      })
      (fetchpatch2 {
        name = "plugin-metadata-missing-distribution.patch";
        url = "https://github.com/fontforge/fontforge/commit/763b8fc6d05815282b83f9668d23cd2fe58e310a.patch?full_index=1";
        hash = "sha256-XKn7q6Kkwux277yde7ian/NqkhWwigYRwLjwjv61/ck=";
      })
    ];
    passthru = {
      ciWeight = 8;
      tripwire = {
        stillNeeded = pkgs.fontforge.version == "20251009";
        reason = "check fontforge patches on version > 20251009";
      };
    };
  }
)
