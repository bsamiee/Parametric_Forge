{ config, ... }:
let
  inherit (config.local) manifest;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;

      # --- [EXTENSIONS] -----------------------------------------------------------------
      extensions = lib.mapAttrs (
        _: assets:
        let
          asset = assets.${system};
        in
        {
          path = lib.head (builtins.match "https://extensions\\.duckdb\\.org/(.+)\\.gz" asset.url);
          gz = pkgs.fetchurl { inherit (asset) url hash; };
        }
      ) manifest.pins.duckdb.extensions;
      duckdbExtensions = pkgs.runCommandLocal "duckdb-extensions" { } (
        lib.concatMapAttrsStringSep "\n" (_: extension: ''
          mkdir -p "$out/${dirOf extension.path}"
          gzip -dc ${extension.gz} > "$out/${extension.path}"
        '') extensions
      );

      # --- [LIMITS] ---------------------------------------------------------------------
      limits =
        if config.local.host.isDarwin then
          {
            memory = "16GiB";
            temp = "64GiB";
          }
        else
          {
            memory = "2GiB";
            temp = "8GiB";
          };
    in
    {
      # --- [SQLITE_SCANNER] -------------------------------------------------------------
      options.local.duckdb.sqliteScanner = lib.mkOption {
        readOnly = true;
        type = lib.types.str;
        default = "${duckdbExtensions}/${extensions.sqlite_scanner.path}";
      };

      config.home = {
        # --- [PACKAGES] -----------------------------------------------------------------
        packages = [ (pkgFor "duckdb") ];

        # --- [DUCKDBRC] -----------------------------------------------------------------
        # Writable XDG dir at [0] for ad-hoc INSTALL; read-only Nix store at [1] for offline LOAD.
        file.".duckdbrc".text = ''
          .startup_text none
          SET temp_directory = '${config.xdg.cacheHome}/duckdb';
          SET secret_directory = '${config.xdg.dataHome}/duckdb/stored_secrets';
          SET extension_directories = ['${config.xdg.dataHome}/duckdb/extensions', '${duckdbExtensions}'];
          SET max_temp_directory_size = '${limits.temp}';
          SET memory_limit = '${limits.memory}';
          LOAD excel;
          LOAD spatial;
          SET geometry_always_xy = true;
        '';
      };
    };
}
