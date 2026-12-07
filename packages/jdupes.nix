{
  fetchurl,
  mkPackageOverride,
  pkgs,
}:
mkPackageOverride pkgs.jdupes (
  finalAttrs: _old: {
    version = "1.31.3";
    src = fetchurl {
      url = "https://codeberg.org/jbruchon/jdupes/archive/v${finalAttrs.version}.tar.gz";
      hash = "sha256-P3YYgIIzDMKNN3iDd/DtBrC6GB/NTYiCelnyagw5YWg=";
    };
    patches = [ ];
    nixUpdate = [ "--url=https://codeberg.org/jbruchon/jdupes" ];
  }
)
