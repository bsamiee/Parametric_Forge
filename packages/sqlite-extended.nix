{
  lib,
  libspatialite,
  makeBinaryWrapper,
  runCommand,
  sqlean,
  sqlite-interactive,
  sqlite-vec,
  writeText,
}:

# --- [PACKAGE] --------------------------------------------------------------------------

runCommand "sqlite-extended"
  {
    nativeBuildInputs = [ makeBinaryWrapper ];
    meta = {
      description = "SQLite interactive shell preloaded with SQLean, sqlite-vec, and SpatiaLite";
      license = lib.licenses.mit;
      mainProgram = "sqlite-extended";
    };
  }
  ''
    makeBinaryWrapper ${lib.getExe' sqlite-interactive "sqlite3"} "$out/bin/sqlite-extended" \
      --add-flags "-init ${writeText "sqlite-extended.sql" ''
        .load ${sqlean}/lib/sqlean
        .load ${sqlite-vec}/lib/vec0
        .load ${libspatialite}/lib/mod_spatialite
      ''}"
  ''
