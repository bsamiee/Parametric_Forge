{
  muparser,
  pkgs,
}:
pkgs.gdal.overrideAttrs (old: {
  buildInputs = old.buildInputs ++ [ muparser ];
  cmakeFlags = old.cmakeFlags ++ [ "-DGDAL_USE_MUPARSER=ON" ];
  doInstallCheck = false;
})
