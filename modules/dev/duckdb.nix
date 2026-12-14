{ config, siteOptions, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config) xdg;
      inherit (config.local) host site;
      inherit (pkgs.stdenv.hostPlatform) system;
      dataDir = "${xdg.dataHome}/duckdb";
      sql =
        v:
        {
          string = "'${lib.replaceStrings [ "'" ] [ "''" ] v}'";
          list = "[${lib.concatMapStringsSep ", " sql v}]";
        }
        .${builtins.typeOf v} or (builtins.toJSON v);
      set = name: value: "SET ${name} = ${sql value};";

      # --- [EXTENSIONS] -----------------------------------------------------------------

      pin = manifest.pins.duckdb;
      extDir = "v${pin.version}/${manifest.packages.duckdb.source.extPlatforms.${system}}";
      extensions = pkgs.runCommandLocal "duckdb-extensions-${pin.version}" { } ''
        mkdir -p "$out/${extDir}"
        ${lib.concatMapAttrsStringSep "\n" (
          name: assets:
          ''gzip -dc ${pkgs.fetchurl assets.${system}} > "$out/${extDir}/${name}.duckdb_extension"''
        ) pin.extensions}
      '';

      # --- [SETTINGS] -------------------------------------------------------------------

      settings = {
        temp_directory = "${xdg.cacheHome}/duckdb";
        secret_directory = "${dataDir}/stored_secrets";
        max_temp_directory_size = "64GiB";
        memory_limit = "50%";
        external_file_cache_spill = true;
        parquet_metadata_cache = true;
        enable_http_metadata_cache = true;
        progress_bar_time = 1000;
        geometry_always_xy = true;
      }
      // lib.optionalAttrs (host.cores != null) { threads = host.cores; };
      baseRc = lib.concatLines (
        [
          ".startup_text none"
          ".auto_format on"
          # Writable XDG dir at [0] takes ad-hoc INSTALL, read-only Nix store at [1] serves offline autoload
          (set "extension_directories" [
            "${dataDir}/extensions"
            "${extensions}"
          ])
        ]
        ++ lib.mapAttrsToList set settings
      );
      r2Secret = "CREATE SECRET r2 (TYPE r2, KEY_ID getenv('R2_ACCESS_KEY_ID'), SECRET getenv('R2_SECRET_ACCESS_KEY'), ACCOUNT_ID ${sql site.network.cloudflare.accountId});";
      githubSecret = "CREATE SECRET github (TYPE http, BEARER_TOKEN getenv('GITHUB_TOKEN'), SCOPE 'https://api.github.com');";
      mkRc =
        name: secrets:
        pkgs.writeText "duckdbrc-${name}" (
          baseRc
          + lib.optionalString (secrets != [ ]) (
            lib.concatLines ([ ".output /dev/null" ] ++ secrets ++ [ ".output" ])
          )
        );
      rcGithub = mkRc "github" [ githubSecret ];
      rcR2 = mkRc "r2" [ r2Secret ];
      rcBoth = mkRc "all" [
        r2Secret
        githubSecret
      ];
      duckdbBin = lib.getExe pkgs.local.duckdb;
      # Guard CREATE SECRET behind non-empty credentials so unset environments skip httpfs autoload and empty secrets
      duckdbWrapped = pkgs.writeShellScriptBin "duckdb" ''
        for arg; do
          case $arg in
            -init | --init | -init=* | --init=*) exec ${lib.escapeShellArg duckdbBin} "$@" ;;
          esac
        done
        has_r2=0
        [[ -z ''${R2_ACCESS_KEY_ID-} || -z ''${R2_SECRET_ACCESS_KEY-} ]] || has_r2=1
        has_gh=0
        [[ -z ''${GITHUB_TOKEN-} ]] || has_gh=1
        case "$has_r2$has_gh" in
          11) exec ${lib.escapeShellArg duckdbBin} -init ${rcBoth} "$@" ;;
          10) exec ${lib.escapeShellArg duckdbBin} -init ${rcR2} "$@" ;;
          01) exec ${lib.escapeShellArg duckdbBin} -init ${rcGithub} "$@" ;;
          *) exec ${lib.escapeShellArg duckdbBin} "$@" ;;
        esac
      '';
    in
    {
      imports = [ siteOptions ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # Extensions INSTALL fetched for an earlier DuckDB build never load again
      local.redeploy.cleaners.duckdb.reap."." = {
        dirs = [ "${dataDir}/extensions" ];
        when = "[[ \${path##*/} != v${pin.version} ]]";
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ duckdbWrapped ];

      # --- [DUCKDB] ---------------------------------------------------------------------

      home.sessionVariables.DUCKDB_HISTORY = "${xdg.stateHome}/duckdb_history";

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      # CLI reads ~/.duckdbrc when no secrets wrapper -init applies; spatial autoloads on demand from extension_directories
      home.file.".duckdbrc".text = baseRc;
    };
}
