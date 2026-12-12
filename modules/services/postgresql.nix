{
  aspects,
  portOptions,
  siteOptions,
  ...
}:
{

  # --- [BASE] ---------------------------------------------------------------------------

  flake.modules.nixos.base = {
    imports = [ aspects.nixos.postgresql ];
  };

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
        mkMerge
        mkOption
        types
        ;
      isDeploy = config.local.host.deploy or false;
      inherit (config.local.site) network;
      pg = config.services.postgresql;
      cfg = config.local.postgresql;
      usesIoUring = (pg.settings.io_method or "worker") == "io_uring";

      # --- [PROFILES]

      profileSpec =
        {
          oltp = {
            cacheNum = 5;
            cacheDen = 8;
            workDiv = 8;
            workCap = 64;
            maintDiv = 32;
            workerMult = 1;
            parallelDiv = 2;
            maxWal = "2GB";
            minWal = "512MB";
          };
          mixed = {
            cacheNum = 5;
            cacheDen = 8;
            workDiv = 6;
            workCap = 128;
            maintDiv = 32;
            workerMult = 1;
            parallelDiv = 2;
            maxWal = "2GB";
            minWal = "512MB";
          };
          warehouse = {
            cacheNum = 3;
            cacheDen = 4;
            workDiv = 4;
            workCap = 256;
            maintDiv = 16;
            workerMult = 2;
            parallelDiv = 1;
            maxWal = "4GB";
            minWal = "1GB";
          };
          minimal = {
            cacheNum = 1;
            cacheDen = 1;
            workDiv = 8;
            workCap = 64;
            maintDiv = 32;
            workerMult = 1;
            parallelDiv = 2;
            maxWal = "512MB";
            minWal = "128MB";
          };
        }
        .${cfg.profile};
      sharedBuffersMB = lib.max 64 (cfg.tunedForRamMB / 4);
      effectiveCacheMB = lib.max 128 ((cfg.tunedForRamMB * profileSpec.cacheNum) / profileSpec.cacheDen);
      maintenanceWorkMemMB = lib.min 2048 (lib.max 64 (cfg.tunedForRamMB / profileSpec.maintDiv));
      workMemMB = lib.max 4 (
        lib.min profileSpec.workCap (cfg.tunedForRamMB / (cfg.maxConnections * profileSpec.workDiv))
      );
      maxWorkerProcesses = lib.max 4 (cfg.vcpus * profileSpec.workerMult);
      maxParallelWorkers = lib.max 1 (cfg.vcpus / profileSpec.parallelDiv);
      maxParallelPerOp = lib.max 1 (maxParallelWorkers / 2);

      # --- [RESTIC_VERIFY]

      # Runs via writeShellApplication outside systemd specifier parsing so %V stays %V
      resticVerify = pkgs.writeShellApplication {
        name = "restic-verify-postgresql";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.gnugrep
          config.services.restic.backups.postgresql.package
        ];
        text = ''
          # Deterministic 4-week full-pack sweep (slices 1/4..4/4 by ISO week) = 100% coverage every 28 days
          week=''${ date +%V; }
          slice=$(( (10#$week - 1) % 4 + 1 ))/4
          restic check --read-data-subset="$slice"

          # Zero-disk SIGPIPE-safe streaming restore proof: tail reads 100% of dump before grep checks trailer
          trailer=''${ restic dump latest /all.sql | tail -n 10; }
          grep -Fq 'PostgreSQL database dump complete' <<<"$trailer"
        '';
      };
    in
    {
      imports = [
        aspects.nixos.systemd-hardening
        portOptions
        siteOptions
      ];

      # --- [OPTIONS]

      options.local.postgresql = {
        profile = mkOption {
          type = types.enum [
            "oltp"
            "mixed"
            "warehouse"
            "minimal"
          ];
          default = "oltp";
        };
        tunedForRamMB = mkOption {
          type = types.ints.positive;
          default = if cfg.profile == "minimal" then 512 else 8192;
        };
        vcpus = mkOption {
          type = types.ints.positive;
          default = if cfg.profile == "minimal" then 2 else 4;
        };
        maxConnections = mkOption {
          type = types.ints.positive;
          default = if cfg.profile == "minimal" then 32 else 64;
        };
        ioMethod = mkOption {
          type = types.enum [
            "io_uring"
            "worker"
            "sync"
          ];
          default = "io_uring";
        };
        walCompression = mkOption {
          type = types.enum [
            "zstd"
            "lz4"
            "pglz"
            "off"
          ];
          default = "zstd";
        };
        parallelAutovacuumWorkers = mkOption {
          type = types.ints.positive;
          default = if cfg.profile == "minimal" then 1 else 2;
        };
        nocow = mkOption {
          type = types.bool;
          default = true;
        };
        backup = {
          enable = mkOption {
            type = types.bool;
            default = isDeploy && (network.backup.b2Bucket or null) != null;
          };
          calendar = mkOption {
            type = types.str;
            default = "*-*-* 02:30:00";
          };
          verifyCalendar = mkOption {
            type = types.str;
            default = "Sun 03:30";
          };
        };
      };

      config = mkIf pg.enable (mkMerge [
        {

          # --- [POSTGRESQL]

          local.ports = lib.optionalAttrs ((pg.settings.listen_addresses or "localhost") != "") {
            ${toString (pg.settings.port or 5432)} = "postgresql";
          };

          services.postgresql = {
            # Priority 900 beats nixpkgs mkDefault (1000) postgresql_18 while allowing host overrides (100)
            package = lib.mkOverride 900 pkgs.postgresql_19;
            # Strict per-DB peer isolation over Unix socket; overrides niks3.nix's `local all niks3 peer`
            authentication = lib.mkForce ''
              local all      postgres peer map=postgres
              local sameuser all      peer
            '';
            initialScript = pkgs.writeText "pg-init.sql" ''
              CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
              \connect template1
              CREATE EXTENSION IF NOT EXISTS pg_stat_statements;
            '';
            settings = {
              # Beat nixpkgs priority-100 "localhost" while yielding cleanly to enableTCPIP = true and explicit host overrides
              listen_addresses = mkIf (!pg.enableTCPIP) (lib.mkOverride 90 "");
              max_connections = mkDefault cfg.maxConnections;
              shared_buffers = mkDefault "${toString sharedBuffersMB}MB";
              effective_cache_size = mkDefault "${toString effectiveCacheMB}MB";
              work_mem = mkDefault "${toString workMemMB}MB";
              maintenance_work_mem = mkDefault "${toString maintenanceWorkMemMB}MB";
              max_worker_processes = mkDefault maxWorkerProcesses;
              max_parallel_workers = mkDefault maxParallelWorkers;
              max_parallel_workers_per_gather = mkDefault maxParallelPerOp;
              max_parallel_maintenance_workers = mkDefault maxParallelPerOp;
              io_method = mkDefault cfg.ioMethod;
              # Coalesce adjacent NVMe/virtio-scsi io_uring streams (PG 19 default 128kB for both)
              io_max_combine_limit = mkDefault "512kB";
              io_combine_limit = mkDefault "256kB";
              effective_io_concurrency = mkDefault 200;
              maintenance_io_concurrency = mkDefault 100;
              random_page_cost = mkDefault 1.1;
              wal_compression = mkDefault cfg.walCompression;
              checkpoint_timeout = mkDefault "15min";
              max_wal_size = mkDefault profileSpec.maxWal;
              min_wal_size = mkDefault profileSpec.minWal;
              autovacuum_worker_slots = mkDefault (lib.max 4 (cfg.parallelAutovacuumWorkers * 2));
              autovacuum_max_workers = mkDefault cfg.parallelAutovacuumWorkers;
              autovacuum_naptime = mkDefault "30s";
              autovacuum_vacuum_scale_factor = mkDefault 5.0e-2;
              autovacuum_analyze_scale_factor = mkDefault 2.0e-2;
              autovacuum_vacuum_cost_limit = mkDefault 400;
              idle_in_transaction_session_timeout = mkDefault "5min";
              # Bound lock pileups across migrations/GC without aborting streaming pg_dumpall
              lock_timeout = mkDefault "30s";
              shared_preload_libraries = [ "pg_stat_statements" ];
              track_io_timing = mkDefault true;
              track_wal_io_timing = mkDefault true;
              # Drop PG's redundant %m timestamp under journald; add multi-tenant attribution
              log_line_prefix = mkDefault "user=%u db=%d app=%a [%p] ";
              log_min_duration_statement = mkDefault 500;
              log_lock_waits = mkDefault true;
              log_temp_files = mkDefault 0;
              log_autovacuum_min_duration = mkDefault "1s";
            };
          };

          # Block live switch across PostgreSQL major versions alone
          system.switch.inhibitors.postgresqlMajor = lib.versions.major pg.package.version;

          # --- [OOM_AND_IO_URING]

          systemd.services.postgresql = {
            # Shield postmaster while resetting forked client backends to killable score 0
            environment = {
              PG_OOM_ADJUST_FILE = "/proc/self/oom_score_adj";
              PG_OOM_ADJUST_VALUE = "0";
            };
            serviceConfig = mkMerge [
              {
                OOMScoreAdjust = -900;
                ManagedOOMPreference = mkDefault "avoid";
              }
              (mkIf usesIoUring { LimitMEMLOCK = "infinity"; })
            ];
          };
        }
        (mkIf cfg.nocow {

          # --- [BTRFS_NOCOW]

          environment.systemPackages = [ pkgs.e2fsprogs ];
          systemd.tmpfiles.settings."10-postgresql-nocow"."/var/lib/postgresql" = {
            d = {
              user = "postgres";
              group = "postgres";
              mode = "0750";
            };
            h.argument = "+C";
          };
        })
        (mkIf cfg.backup.enable (
          let
            inherit (config.local) user;
            inherit (config.local.machineSecrets) secrets;
            placeholders = config.local.machineSecrets.placeholder;
            hostName = config.local.host.name or config.networking.hostName;
          in
          {

            # --- [OFFSITE_BACKUP]

            local.machineSecrets = {
              secrets = {
                b2-account-id.ref = user.onePassword.ref "BACKBLAZE_ACCESS_KEY_ID/token";
                b2-account-key.ref = user.onePassword.ref "BACKBLAZE_SECRET_ACCESS_KEY/token";
                # Passed via RESTIC_PASSWORD_FILE so restic.nix Bash `source` never interprets password metacharacters
                restic-password = {
                  ref = user.onePassword.ref "RESTIC_BACKUP_PASSWORD/password";
                  owner = "postgres";
                  group = "postgres";
                  services = {
                    restic-backups-postgresql.restart = false;
                    restic-verify-postgresql.restart = false;
                  };
                };
              };
              templates."restic-pg.env" = {
                owner = "postgres";
                group = "postgres";
                services = {
                  restic-backups-postgresql.restart = false;
                  restic-verify-postgresql.restart = false;
                };
                content = ''
                  B2_ACCOUNT_ID=${placeholders.b2-account-id}
                  B2_ACCOUNT_KEY=${placeholders.b2-account-key}
                '';
              };
            };

            services.restic.backups.postgresql = {
              user = "postgres";
              initialize = true;
              repository = "b2:${network.backup.b2Bucket}:${hostName}/postgresql";
              passwordFile = secrets.restic-password.path;
              environmentFile = config.local.machineSecrets.templates."restic-pg.env".path;
              command = [
                "${lib.getExe' pg.finalPackage "pg_dumpall"}"
                "--clean"
                "--if-exists"
              ];
              extraBackupArgs = [
                "--stdin-filename"
                "all.sql"
                "--tag"
                "postgresql"
              ];
              pruneOpts = [
                "--keep-daily 14"
                "--keep-weekly 4"
                "--keep-monthly 6"
              ];
              timerConfig = {
                OnCalendar = cfg.backup.calendar;
                RandomizedDelaySec = "15m";
                Persistent = true;
              };
            };

            systemd.services.restic-backups-postgresql = {
              requires = [ "postgresql.target" ];
              after = [ "postgresql.target" ];
              hardening = {
                profile = "oneshot";
                memoryDenyWriteExecute = true;
                maxExposure = 30;
              };
            };

            systemd.services.restic-verify-postgresql =
              let
                backupUnit = config.systemd.services.restic-backups-postgresql;
              in
              {
                description = "Verify PostgreSQL Restic repository integrity and latest SQL dump";
                wants = [ "network-online.target" ];
                after = [
                  "network-online.target"
                  "restic-backups-postgresql.service"
                ];
                # Strip systemd-synthesized PATH (restic.nix adds ssh) so it never collides with this unit's own PATH
                environment = removeAttrs backupUnit.environment [ "PATH" ];
                serviceConfig = {
                  Type = "oneshot";
                  ExecStart = lib.getExe resticVerify;
                  inherit (backupUnit.serviceConfig)
                    User
                    EnvironmentFile
                    CacheDirectory
                    CacheDirectoryMode
                    ;
                };
                hardening = {
                  profile = "oneshot";
                  memoryDenyWriteExecute = true;
                  maxExposure = 30;
                };
              };

            systemd.timers.restic-verify-postgresql = {
              wantedBy = [ "timers.target" ];
              timerConfig = {
                OnCalendar = cfg.backup.verifyCalendar;
                RandomizedDelaySec = "30m";
                Persistent = true;
              };
            };
          }
        ))
      ]);
    };
}
