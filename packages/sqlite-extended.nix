{
  lib,
  libspatialite,
  makeBinaryWrapper,
  runCommandLocal,
  sqlean,
  sqlite-interactive,
  sqlite-vec,
  writeText,
}:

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
      --add-flag "-cmd" --add-flag ".read ${writeText "sqlite-extended.sql" ''
        .load ${sqlean}/lib/sqlean
        .load ${sqlite-vec}/lib/vec0
        .load ${libspatialite}/lib/mod_spatialite
      ''}"
  ''
