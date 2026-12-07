{
  lib,
  libspatialite,
  sqlean,
  sqlite-interactive,
  sqlite-vec,
  stdenv,
  writeShellApplication,
  writeText,
}:
let
  ext = stdenv.hostPlatform.extensions.sharedLibrary;
  base = [
    "regexp"
    "uuid"
    "stats"
    "text"
    "time"
    "crypto"
    "math"
  ];
  extras = {
    safe = [ ];
    extended = [
      "define"
      "vsv"
      "fuzzy"
      "ipaddr"
    ];
    fileio = [ "fileio" ];
  };
  profiles =
    extras
    // {
      all =
        extras
        |> lib.attrValues
        |> lib.concatLists
        |> lib.unique;
    }
    |> lib.mapAttrs (
      name: mods:
      writeText "sqlite-extended-${name}.sql" (
        lib.concatLines (
          map (mod: ".load ${sqlean}/lib/${mod}${ext}") (base ++ mods)
          ++ [
            ".load ${sqlite-vec}/lib/vec0${ext}"
            ".load ${libspatialite}/lib/mod_spatialite${ext}"
          ]
        )
      )
    );
  profileRows =
    profiles
    |> lib.mapAttrsToList (k: file: "  [${k}]=${lib.escapeShellArg "${file}"}")
    |> lib.concatStringsSep "\n";
in
writeShellApplication {
  name = "sqlite-extended";
  derivationArgs.strictDeps = true;
  meta = {
    description = "SQLite interactive shell preloaded with SQLean, sqlite-vec, and SpatiaLite";
    license = lib.licenses.mit;
    platforms = lib.platforms.unix;
  };
  text = ''
    declare -A profiles=(
    ${profileRows}
    )
    profile=''${SQLITE_EXTENDED_PROFILE:-safe}
    [[ -v profiles[$profile] ]] || {
      printf 'sqlite-extended: unknown SQLITE_EXTENDED_PROFILE=%s; expected one of: %s\n' \
        "$profile" "${toString (lib.attrNames profiles)}" >&2
      exit 2
    }
    exec ${lib.getExe' sqlite-interactive "sqlite3"} -init "''${profiles[$profile]}" "$@"
  '';
}
