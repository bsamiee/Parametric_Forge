{
  lib,
  libspatialite,
  makeBinaryWrapper,
  runCommandLocal,
  sqlean,
  sqlite-interactive,
  sqlite-vec,
}:

let
  extensions = [
    "${sqlean}/lib/sqlean"
    "${sqlite-vec}/lib/vec0"
    "${libspatialite}/lib/mod_spatialite"
  ];
in

# --- [PACKAGE] --------------------------------------------------------------------------

runCommandLocal "sqlite-extended"
  {
    nativeBuildInputs = [ makeBinaryWrapper ];
    meta = {
      description = "SQLite interactive shell preloaded with SQLean, sqlite-vec, and SpatiaLite";
      license = lib.licenses.mit;
      mainProgram = "sqlite-extended";
    };
  }
  ''
    makeBinaryWrapper ${lib.getExe sqlite-interactive} "$out/bin/sqlite-extended" \
      ${lib.concatMapStringsSep " " (
        path: "--add-flag -cmd --add-flag ${lib.escapeShellArg ".load ${path}"}"
      ) extensions}
  ''
