{
  fetchurl,
  pkgs,
}:
pkgs.jdupes.overrideAttrs (
  finalAttrs: old: {
    version = "1.31.3";
    src = fetchurl {
      url = "https://codeberg.org/jbruchon/jdupes/archive/v${finalAttrs.version}.tar.gz";
      hash = "sha256-P3YYgIIzDMKNN3iDd/DtBrC6GB/NTYiCelnyagw5YWg=";
    };
    patches = [ ];
    doCheck = false;
    doInstallCheck = false;
    passthru = removeAttrs (old.passthru or { }) [ "updateScript" ] // {
      nixUpdate = [ "--url=https://codeberg.org/jbruchon/jdupes" ];
    };
  }
)
