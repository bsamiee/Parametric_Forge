{
  lib,
  libspatialite,
  sqlean,
  sqlite-interactive,
  sqlite-vec,
  stdenv,
  writeShellApplication,
}:
let
  ext = stdenv.hostPlatform.extensions.sharedLibrary;
  baseModules = [
    "regexp"
    "uuid"
    "stats"
    "text"
    "time"
    "crypto"
    "math"
  ];
  profileRows = {
    safe = [ ];
    extended = [
      "define"
      "vsv"
      "fuzzy"
      "ipaddr"
    ];
    fileio = [ "fileio" ];
  };
  profiles = profileRows // {
    all = lib.unique (lib.concatLists (lib.attrValues profileRows));
  };
  arm = name: mods: "  ${name}) ${lib.optionalString (mods != [ ]) "modules+=(${toString mods}) "};;";
in
writeShellApplication {
  name = "sqlite-extended";
  meta.description = "SQLite interactive shell preloaded with SQLean, sqlite-vec, and SpatiaLite";
  text = ''
    profile="''${SQLITE_EXTENDED_PROFILE:-safe}"
    modules=(${toString baseModules})
    case "$profile" in
    ${lib.concatLines (lib.mapAttrsToList arm profiles)}  *)
        printf 'sqlite-extended: unknown SQLITE_EXTENDED_PROFILE=%s; expected one of: ${toString (lib.attrNames profiles)}\n' "$profile" >&2
        exit 2
        ;;
    esac

    exec ${lib.getExe' sqlite-interactive "sqlite3"} -init <(
      printf '.load ${sqlean}/lib/%s${ext}\n' "''${modules[@]}"
      printf '.load %s\n' '${sqlite-vec}/lib/vec0${ext}' '${libspatialite}/lib/mod_spatialite${ext}'
    ) "$@"
  '';
}
