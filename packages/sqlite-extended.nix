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
    |> lib.mapAttrs (_: mods: base ++ mods);
  profileRows =
    profiles
    |> lib.mapAttrsToList (k: v: "  [${k}]=${lib.escapeShellArg (toString v)}")
    |> lib.concatStringsSep "\n";
in
writeShellApplication {
  name = "sqlite-extended";
  meta.description = "SQLite interactive shell preloaded with SQLean, sqlite-vec, and SpatiaLite";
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
    read -ra modules <<<"''${profiles[$profile]}"
    exec ${lib.getExe' sqlite-interactive "sqlite3"} -init <(
      printf '.load ${sqlean}/lib/%s${ext}\n' "''${modules[@]}"
      printf '.load %s\n' '${sqlite-vec}/lib/vec0${ext}' '${libspatialite}/lib/mod_spatialite${ext}'
    ) "$@"
  '';
}
