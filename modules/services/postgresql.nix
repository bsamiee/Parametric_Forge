{
  aspects,
  portOptions,
  ...
}:
{

  # --- [BASE] ---------------------------------------------------------------------------

  flake.modules.nixos.base.imports = [ aspects.nixos.postgresql ];

  # --- [POSTGRESQL] ---------------------------------------------------------------------

  flake.modules.nixos.postgresql =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (lib)
        mkDefault
        mkIf
        mkOption
        types
        ;
      pg = config.services.postgresql;
      cfg = config.local.postgresql;

      # --- [SOCKET]

      defaultSocket = "/run/postgresql";
      socketDirectories =
        map
          (
            fields:
            let
              quoted = lib.elemAt fields 0;
            in
            if quoted != null then
              lib.replaceStrings [ ''""'' ] [ ''"'' ] quoted
            else
              lib.trim (lib.elemAt fields 3)
          )
          (
            lib.filter builtins.isList (
              builtins.split ''[[:space:]]*"(([^"]|"")*)"[[:space:]]*(,|$)|([^,]+)(,|$)'' (
                lib.defaultTo defaultSocket pg.settings.unix_socket_directories
              )
            )
          );
      # libpq splits hosts at commas and PrivateTmp isolates temporary directories between services.
      sharedSocket =
        path:
        lib.hasPrefix "/" path
        && !(lib.hasPrefix "/tmp/" "${path}/" || lib.hasPrefix "/var/tmp/" "${path}/");
      clientSockets = lib.filter (path: !lib.hasInfix "," path) socketDirectories;
      setupHost = lib.defaultTo (lib.findFirst (lib.hasPrefix "@") null
        clientSockets
      ) cfg.socketDirectory;
      escapeSpecifiers = lib.replaceString "%" "%%";
    in
    {
      imports = [ portOptions ];

      # --- [OPTIONS]

      options.services.postgresql.settings = mkOption {
        type = types.submodule (
          { config, ... }: {
            options = {
              unix_socket_directories = mkOption {
                type = types.nullOr (
                  types.coercedTo (types.listOf types.str) (lib.concatMapStringsSep ", " (
                    path: ''"${lib.replaceString ''"'' ''""'' path}"''
                  )) types.str
                );
                default = null;
                description = "PostgreSQL socket directories, accepted as paths or in native comma-separated syntax.";
              };
              max_connections = mkOption {
                type = types.nullOr (
                  types.coercedTo (types.strMatching "[1-9][0-9]*") lib.toInt types.ints.positive
                );
                default = null;
                description = "PostgreSQL connection limit, used to size working memory when a memory budget is set.";
              };
              work_mem = mkOption {
                type = types.nullOr (types.either types.ints.positive types.str);
                default =
                  let
                    ram = cfg.tunedForRamMB;
                    connections = lib.defaultTo 100 config.max_connections;
                  in
                  # Several plan nodes can allocate work_mem in each active connection.
                  if ram == null then
                    null
                  else
                    "${toString (lib.min 65536 (lib.max 64 (ram * 1024 / (connections * 8))))}kB";
                description = "Memory per query operation, sized from the optional memory budget and connection limit by default.";
              };
            };
          }
        );
      };

      options.local.postgresql = {
        tunedForRamMB = mkOption {
          type = types.nullOr types.ints.positive;
          default = null;
          description = "Memory in MiB available to PostgreSQL and its filesystem cache. Null keeps PostgreSQL's memory defaults.";
        };
        vcpus = mkOption {
          type = types.nullOr types.ints.positive;
          default = null;
          description = "Logical CPUs available to PostgreSQL. Null keeps PostgreSQL's parallel worker defaults.";
        };
        socketDirectory = mkOption {
          type = types.nullOr types.str;
          default = lib.findFirst sharedSocket null clientSockets;
          readOnly = true;
          description = "First filesystem socket directory usable by local PostgreSQL clients.";
        };
        socket = mkOption {
          type = types.nullOr types.str;
          default = lib.mapNullable (lib.replaceString "%%" "%") (
            config.systemd.services.postgresql-setup.environment.PGHOST or null
          );
          readOnly = true;
          description = "Shared filesystem or abstract socket host for libpq setup and readiness.";
        };
        peerIsolation = lib.mkEnableOption "peer access restricted to the database named for the Unix user";
        nocow = lib.mkEnableOption "NOCOW inheritance on the PostgreSQL data directory";
      };

      config = mkIf pg.enable {
        # --- [DEFINITIONS]

        local.ports = lib.optionalAttrs (pg.settings.listen_addresses != "") {
          ${toString pg.settings.port} = "postgresql";
        };
        system.switch.inhibitors.postgresqlMajor = pg.package.psqlSchema;

        # --- [POSTGRESQL]

        services.postgresql = {
          package = lib.mkOverride 900 pkgs.postgresql_19;
          authentication = mkIf cfg.peerIsolation (
            lib.mkOrder 1400 ''
              local all      ${pg.superUser} peer map=postgres
              local sameuser all peer
              local all      all reject
            ''
          );
          initialScript = mkDefault (
            pkgs.writeText "pg-init.sql" ''
              \set ON_ERROR_STOP on
              CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
              \connect template1
              CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
            ''
          );
          settings = lib.mkMerge [
            {
              shared_preload_libraries = [ "pg_stat_statements" ];
              log_line_prefix = mkDefault "user=%u db=%d app=%a [%p] ";
              log_lock_waits = mkDefault true;
              track_io_timing = mkDefault true;
              track_wal_io_timing = mkDefault true;
            }
            (mkIf (cfg.tunedForRamMB != null) (
              let
                ram = cfg.tunedForRamMB;
              in
              {
                shared_buffers = mkDefault "${toString (lib.max 1 (ram / 4))}MB";
                effective_cache_size = mkDefault "${toString (lib.max 1 (ram * 3 / 4))}MB";
                autovacuum_work_mem = mkIf (ram < 2048) (mkDefault "${toString (lib.max 1 (ram / 32))}MB");
              }
            ))
            (mkIf (cfg.vcpus != null) {
              max_parallel_workers = mkDefault (lib.min 8 (cfg.vcpus / 2));
            })
          ];
        };

        systemd.services = {
          postgresql = {
            environment = {
              PG_OOM_ADJUST_FILE = "/proc/self/oom_score_adj";
              PG_OOM_ADJUST_VALUE = "0";
            };
            serviceConfig = {
              OOMScoreAdjust = -900;
              ManagedOOMPreference = mkDefault "avoid";
              LimitMEMLOCK = mkIf ((pg.settings.io_method or null) == "io_uring") "infinity";
              ReadWritePaths = map (path: escapeSpecifiers (builtins.toJSON path)) (
                lib.filter (path: lib.hasPrefix "/" path && path != defaultSocket) socketDirectories
              );
            };
          };
          postgresql-setup.environment.PGHOST = mkIf (setupHost != null) (
            mkDefault (escapeSpecifiers setupHost)
          );
        };

        # --- [STORAGE]

        environment.systemPackages = mkIf cfg.nocow [ pkgs.e2fsprogs ];
        systemd.tmpfiles.settings."10-postgresql-nocow".${escapeSpecifiers pg.dataDir} = mkIf cfg.nocow {
          d = {
            user = ":postgres";
            group = ":postgres";
            mode = ":0700";
          };
          h.argument = "+C";
        };
      };
    };
}
