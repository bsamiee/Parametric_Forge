{
  fetchpatch,
  pkgs,
}:
pkgs.fontforge.overrideAttrs (old: {
  patches = (old.patches or [ ]) ++ [
    (fetchpatch {
      url = "https://github.com/fontforge/fontforge/commit/fbc4114e1af657b0889f78d24f70c4d56937d189.patch";
      hash = "sha256-ALyD7faiy1RuOXyTTG+U+ab+9w4KA6bVZOGXrK6WqGA=";
    })
    (fetchpatch {
      url = "https://github.com/fontforge/fontforge/commit/763b8fc6d05815282b83f9668d23cd2fe58e310a.patch";
      hash = "sha256-q+HQoEldmaWfWwUbEkadQCHotGARuArIxfFfEH4k6Zc=";
    })
  ];
})
