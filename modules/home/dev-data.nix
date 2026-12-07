{
  flake.modules.homeManager = {
    core =
      {
        config,
        lib,
        manifest,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) system;
        inherit (config.local) host;
        duckdb = pkgFor "duckdb";
        duckdbPlatform = manifest.sources.duckdb.extPlatforms.${system};
        duckdbExtensionRows = manifest.extensions.duckdb-extensions.rows;
        duckdbLoads = duckdbExtensionRows |> lib.filterAttrs (_: row: row.load or false) |> lib.attrNames;
        extSubdir = "v${duckdb.version}/${duckdbPlatform}";
        duckdbExtensions = pkgs.runCommandLocal "duckdb-extensions" { } ''
          mkdir -p "$out/${extSubdir}"
          ${lib.concatMapAttrsStringSep "\n" (
            name: row:
            let
              gz = pkgs.fetchurl { inherit (row.assets.${system}) url hash; };
            in
            ''gzip -dc ${gz} > "$out/${extSubdir}/${name}.duckdb_extension"''
          ) duckdbExtensionRows}
        '';
        memoryLimit = if host.hasGui then "16GiB" else "2GiB";
        maxTempSize = if host.hasGui then "64GiB" else "8GiB";
      in
      {
        options.local.duckdb = lib.mkOption {
          readOnly = true;
          type = lib.types.submodule {
            options = {
              extensionsDir = lib.mkOption { type = lib.types.str; };
              sqliteScanner = lib.mkOption { type = lib.types.str; };
            };
          };
          default = {
            extensionsDir = "${duckdbExtensions}";
            sqliteScanner = "${duckdbExtensions}/${extSubdir}/sqlite_scanner.duckdb_extension";
          };
        };

        config = {
          home = {
            packages = [
              duckdb
              (pkgFor "sqlite-extended")
            ];

            # Writable XDG dir at [0] for ad-hoc INSTALL; read-only Nix store at [1] for offline LOAD.
            file.".duckdbrc".text = ''
              .startup_text none
              SET temp_directory = '${config.xdg.cacheHome}/duckdb';
              SET secret_directory = '${config.xdg.dataHome}/duckdb/stored_secrets';
              SET extension_directories = ['${config.xdg.dataHome}/duckdb/extensions', '${duckdbExtensions}'];
              SET max_temp_directory_size = '${maxTempSize}';
              SET memory_limit = '${memoryLimit}';
              ${
                lib.concatMapStrings (name: "LOAD ${name};\n") duckdbLoads
              }${lib.optionalString (lib.elem "spatial" duckdbLoads) "SET geometry_always_xy = true;\n"}'';
          };
        };
      };

    dev =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
      in
      {
        home.packages = [
          (pkgFor "gdal")
          pkgs.pdal
        ]
        ++ lib.optionals host.hasGui [
          (pkgFor "energyplus")
          (pkgFor "openstudio")
          (pkgFor "ifcconvert")
        ];
      };
  };
}
