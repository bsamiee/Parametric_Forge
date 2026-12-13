{ config, ... }:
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
      inherit (lib) types;
      inherit (pkgs.stdenv.hostPlatform) isDarwin system;
      cfg = config.local.duckdb;

      # --- [EXTENSIONS] -----------------------------------------------------------------

      pin = manifest.pins.duckdb;
      dataDir = "${config.xdg.dataHome}/duckdb";
      defaultsPath = "duckdb/defaults.sql";
      extDir = "v${pin.version}/${manifest.packages.duckdb.source.extPlatforms.${system}}";
      extensions = lib.mapAttrs (
        name: assets:
        let
          extension = pkgs.runCommandLocal "${name}-extension" { } ''
            mkdir -p "$out"
            ${lib.getExe pkgs.gzip} -dc ${pkgs.fetchurl assets.${system}} > "$out/${name}.duckdb_extension"
          '';
        in
        "${extension}/${name}.duckdb_extension"
      ) pin.extensions;
      duckdbExtensions = pkgs.linkFarm "duckdb-extensions" (
        map
          (name: {
            name = "${extDir}/${name}.duckdb_extension";
            path = extensions.${name};
          })
          (
            lib.unique (
              [ "sqlite_scanner" ]
              ++ cfg.offlineExtensions
              ++ lib.intersectLists cfg.loadExtensions (lib.attrNames pin.extensions)
            )
          )
      );

      # --- [BUILDERS] -------------------------------------------------------------------

      ro =
        type: default: text:
        lib.mkOption {
          readOnly = true;
          inherit type default;
          defaultText = lib.literalMD text;
        };
      opt = type: default: lib.mkOption { inherit type default; };
      sql =
        v: if builtins.isString v then "'${lib.replaceStrings [ "'" ] [ "''" ] v}'" else builtins.toJSON v;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      # Pinned extensions load only into the DuckDB build they were compiled for
      options.local.duckdb = {
        package = ro types.package pkgs.local.duckdb "`pkgs.local.duckdb`";
        sqliteScanner = ro types.str extensions.sqlite_scanner "derived";
        extensionSetupSql =
          ro types.str
            "SET extension_directories = [${sql "${dataDir}/extensions"}, ${sql "${duckdbExtensions}"}];"
            "derived";
        offlineExtensions = opt (types.listOf (types.enum (lib.attrNames pin.extensions))) [
          "excel"
          "httpfs"
        ];
        loadExtensions = opt (types.listOf types.str) [ "spatial" ];
        dotCommands = opt (types.listOf types.str) [
          ".startup_text none"
          ".auto_format on"
          ".highlight_mode dark"
        ];
        settings = opt (types.attrsOf (types.either types.bool (types.either types.int types.str))) { };
        initSql = opt types.lines "";
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.duckdb.settings = lib.mapAttrs (_: lib.mkDefault) (
        {
          temp_directory = "${config.xdg.cacheHome}/duckdb";
          secret_directory = "${dataDir}/stored_secrets";
          max_temp_directory_size = if isDarwin then "64GiB" else "8GiB";
          memory_limit = "50%";
          external_file_cache_spill = true;
          parquet_metadata_cache = true;
          enable_http_metadata_cache = true;
          progress_bar_time = 1000;
        }
        // lib.optionalAttrs (lib.elem "spatial" cfg.loadExtensions) { geometry_always_xy = true; }
      );

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ cfg.package ];

      # --- [DUCKDB] ---------------------------------------------------------------------

      config.home.sessionVariables.DUCKDB_HISTORY = "${config.xdg.stateHome}/duckdb_history";
      # Writable XDG dir at [0] takes ad-hoc INSTALL, read-only Nix store at [1] serves offline LOAD
      config.xdg.configFile.${defaultsPath}.text = lib.concatLines (
        cfg.dotCommands
        ++ [ cfg.extensionSetupSql ]
        ++ map (ext: "LOAD ${ext};") cfg.loadExtensions
        ++ lib.mapAttrsToList (name: value: "SET ${name} = ${sql value};") cfg.settings
        ++ lib.optional (cfg.initSql != "") cfg.initSql
      );

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.local.initialFiles.duckdb = {
        target = "${config.home.homeDirectory}/.duckdbrc";
        source = pkgs.writeText "duckdbrc" ''
          .read ${builtins.toJSON "${config.xdg.configHome}/${defaultsPath}"}
        '';
      };
    };
}
