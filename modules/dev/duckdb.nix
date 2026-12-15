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
          # Spatial is absent from DuckDB's autoloadable set, so neither its functions nor geometry_always_xy resolve until loaded
          "LOAD spatial;"
        ]
        ++ lib.mapAttrsToList set settings
      );
      r2Secret = "CREATE SECRET r2 (TYPE r2, KEY_ID getenv('R2_ACCESS_KEY_ID'), SECRET getenv('R2_SECRET_ACCESS_KEY'), ACCOUNT_ID ${sql site.network.cloudflare.accountId});";
      githubSecret = "CREATE SECRET github (TYPE http, BEARER_TOKEN getenv('GITHUB_TOKEN'), SCOPE 'https://api.github.com');";
      # Credential key the wrapper derives from the environment, each naming the secrets its rc creates
      rcFiles =
        lib.mapAttrs
          (
            name: secrets:
            pkgs.writeText "duckdbrc-${name}" (
              baseRc
              + lib.optionalString (secrets != [ ]) (
                lib.concatLines ([ ".output /dev/null" ] ++ secrets ++ [ ".output" ])
              )
            )
          )
          {
            base = [ ];
            r2 = [ r2Secret ];
            gh = [ githubSecret ];
            r2gh = [
              r2Secret
              githubSecret
            ];
          };
      # Guard CREATE SECRET behind non-empty credentials so unset environments skip httpfs autoload and empty secrets; a later -init overrides it
      duckdbWrapped = pkgs.writeShellScriptBin "duckdb" ''
        declare -A rc=(${lib.concatMapAttrsStringSep " " (key: rc: "[${key}]=${rc}") rcFiles})
        key=''${R2_ACCESS_KEY_ID:+''${R2_SECRET_ACCESS_KEY:+r2}}''${GITHUB_TOKEN:+gh}
        exec ${lib.escapeShellArg (lib.getExe pkgs.local.duckdb)} -init "''${rc[''${key:-base}]}" "$@"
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
    };
}
