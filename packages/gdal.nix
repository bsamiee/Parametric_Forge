{
  muparser,
  pkgs,
}:
pkgs.gdal.overrideAttrs (
  _finalAttrs: old: {
    strictDeps = true;
    buildInputs = old.buildInputs ++ [ muparser ];
    cmakeFlags = old.cmakeFlags ++ [ "-DGDAL_USE_MUPARSER=ON" ];
    doInstallCheck = false;
  }
)
