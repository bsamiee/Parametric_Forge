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
      inherit (pkgs.stdenv.hostPlatform) isDarwin system;

      # --- [EXTENSIONS] -----------------------------------------------------------------

      extensions = lib.mapAttrs (name: assets: {
        path = "v${manifest.pins.duckdb.version}/${
          manifest.packages.duckdb.source.extPlatforms.${system}
        }/${name}.duckdb_extension";
        gz = pkgs.fetchurl { inherit (assets.${system}) url hash; };
      }) manifest.pins.duckdb.extensions;
      duckdbExtensions = pkgs.runCommandLocal "duckdb-extensions" { } (
        lib.concatMapAttrsStringSep "\n" (_: extension: ''
          mkdir -p "$out/${dirOf extension.path}"
          gzip -dc ${extension.gz} > "$out/${extension.path}"
        '') extensions
      );
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      # Pinned extensions load only into the DuckDB build they were compiled for
      options.local.duckdb = {
        package = lib.mkOption {
          readOnly = true;
          type = lib.types.package;
          default = pkgs.local.duckdb;
        };
        sqliteScanner = lib.mkOption {
          readOnly = true;
          type = lib.types.str;
          default = "${duckdbExtensions}/${extensions.sqlite_scanner.path}";
        };
        extensionSetupSql = lib.mkOption {
          readOnly = true;
          type = lib.types.str;
          default = "SET extension_directories = ['${config.xdg.dataHome}/duckdb/extensions', '${duckdbExtensions}'];";
        };
        initSql = lib.mkOption {
          type = lib.types.lines;
          default = "";
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ config.local.duckdb.package ];

      # --- [DUCKDB] ---------------------------------------------------------------------

      config.home.sessionVariables.DUCKDB_HISTORY = "${config.xdg.stateHome}/duckdb_history";

      # --- [DUCKDBRC] -------------------------------------------------------------------

      # Writable XDG dir at [0] takes ad-hoc INSTALL, read-only Nix store at [1] serves offline LOAD
      config.home.file.".duckdbrc".text =
        let
          tempLimit = if isDarwin then "64GiB" else "8GiB";
        in
        ''
          .startup_text none
          .auto_format on
          SET temp_directory = '${config.xdg.cacheHome}/duckdb';
          SET secret_directory = '${config.xdg.dataHome}/duckdb/stored_secrets';
          ${config.local.duckdb.extensionSetupSql}
          SET max_temp_directory_size = '${tempLimit}';
          SET memory_limit = '50%';
          SET external_file_cache_spill = true;
          SET progress_bar_time = 1000;
          LOAD spatial;
          SET geometry_always_xy = true;
          ${config.local.duckdb.initSql}
        '';
    };
}
