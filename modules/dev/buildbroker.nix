{ aspects, ... }:
{
  flake.modules = {

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin = {
      # Links the wrapper folder into the user profile, as useUserPackages builds it from these paths
      dev =
        { config, ... }:
        {
          environment.pathsToLink = [
            "/share/${config.home-manager.users.${config.local.user.username}.local.buildbroker.wrapperSubdir}"
          ];
        };
      role-workstation.imports = [ aspects.darwin.dev ];
    };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (lib) mkOption types;
        cfg = config.local.buildbroker;

        # --- [POOLS]

        # The jobserver pool keeps the bare command and agent name, and each admission pool its own
        pools = [
          {
            program = "buildbroker";
            jobserver = true;
            inherit (cfg) jobs runtimeDir tools;
          }
        ]
        ++ lib.mapAttrsToList (
          name: pool:
          pool
          // {
            program = "buildbroker-${name}";
            jobserver = false;
          }
        ) cfg.pools;
        # Unset values leave a pinned wrapper clean of the variable a tool in another pool exported
        settings = pool: {
          # Daemon socket stays outside the temporary-directory cleaner
          BUILDBROKER_RUNTIME_DIR = pool.runtimeDir;
          BUILDBROKER_WRAPPER_SUBDIR = cfg.wrapperSubdir;
          BUILDBROKER_JOBS = if pool.jobs == null then null else toString pool.jobs;
          BUILDBROKER_JOBSERVER = if pool.jobserver then null else "0";
        };
        environment = pool: lib.filterAttrs (_: value: value != null) (settings pool);
        pinned =
          pool:
          lib.concatMapAttrsStringSep " " (
            name: value:
            if value == null then "--unset ${name}" else "--set ${name} ${lib.escapeShellArg value}"
          ) (settings pool);
        defaulted =
          pool:
          lib.concatMapAttrsStringSep " " (name: value: "--set-default ${name} ${lib.escapeShellArg value}") (
            environment pool
          );

        # --- [BUILDBROKER_PACKAGE]

        # Tool wrappers exec buildbroker run directly, in place of upstream's /bin/sh scripts
        # Each pool's command defaults to its pool and its wrappers pin it, while a nested run joins the jobserver it
        # inherits or the admission an ancestor in its own pool holds
        buildbrokerPkg = pkgs.symlinkJoin {
          name = "buildbroker-wrapped";
          paths = [ pkgs.local.buildbroker ];
          nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
          postBuild = ''
            mkdir -p "$out/share/${cfg.wrapperSubdir}"
          ''
          + lib.concatMapStrings (
            pool:
            ''
              rm -f "$out/bin/${pool.program}"
              makeBinaryWrapper ${lib.getExe pkgs.local.buildbroker} "$out/bin/${pool.program}" ${defaulted pool}
            ''
            + lib.concatMapStrings (tool: ''
              makeBinaryWrapper ${lib.getExe pkgs.local.buildbroker} "$out/share/${cfg.wrapperSubdir}/${tool}" ${pinned pool} --add-flags "run ${tool}"
            '') pool.tools
          ) pools;
        };
      in
      {

        # --- [OPTIONS]

        options.local.buildbroker = {
          runtimeDir = mkOption {
            type = types.str;
            default = "${config.xdg.stateHome}/buildbroker";
            description = "Runtime directory for the jobserver pool's control socket, token FIFO, and locks.";
          };
          jobs = mkOption {
            type = types.nullOr types.ints.positive;
            default = null;
            description = "Maximum concurrent jobserver tokens shared across local builds, null for every available CPU.";
          };
          tools = mkOption {
            type = types.listOf types.str;
            default = [
              "cargo"
              "make"
              "ninja"
            ];
            description = "Jobserver-capable build tools wrapped under the user profile, each drawing its jobs from the shared token pool.";
          };
          pools = mkOption {
            type = types.attrsOf (
              types.submodule (
                { name, ... }:
                {
                  options = {
                    tools = mkOption {
                      type = types.listOf types.str;
                      description = "Tools without a jobserver whose build subcommands take one of this pool's slots per run.";
                    };
                    jobs = mkOption {
                      type = types.ints.positive;
                      default = 1;
                      description = "Concurrent runs the pool admits; a tool spreading one run over every core gains only memory from a second.";
                    };
                    runtimeDir = mkOption {
                      type = types.str;
                      default = "${config.xdg.stateHome}/buildbroker-${name}";
                      description = "Runtime directory for this pool's control socket, token FIFO, and locks.";
                    };
                  };
                }
              )
            );
            default = {
              dotnet.tools = [ "dotnet" ];
              swiftlint.tools = [ "swiftlint" ];
              xcode.tools = [
                "swift"
                "xcodebuild"
              ];
            };
            description = "Admission pools, each run by its own buildbroker-<name> agent and command, for tools that parallelize internally.";
          };
          wrapperSubdir = mkOption {
            type = types.str;
            default = "buildbroker/bin";
            description = "Subdirectory under share/ where wrapped tool shims are installed.";
          };
          throttleInterval = mkOption {
            type = types.ints.positive;
            default = 5;
            description = "Minimum seconds between launchd restarts of each foreground buildbroker service.";
          };
        };

        config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

          # --- [DEFINITIONS]

          assertions = [
            {
              assertion = lib.allUnique (lib.concatMap (pool: pool.tools) pools);
              message = "local.buildbroker wraps each tool in one pool, as every wrapper shares ${cfg.wrapperSubdir}";
            }
          ];
          local.shell.prependPath = [ "${config.home.profileDirectory}/share/${cfg.wrapperSubdir}" ];

          # --- [PACKAGES]

          home.packages = [
            buildbrokerPkg
            # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
            pkgs.gnumake
          ];

          # --- [LAUNCHD]

          # Foreground serve stays supervised by launchd and cleanly recreates the pool on capacity changes
          launchd.agents = lib.listToAttrs (
            map (pool: {
              name = pool.program;
              value = {
                enable = true;
                config = {
                  ProgramArguments = [
                    (lib.getExe' buildbrokerPkg "buildbroker")
                    "serve"
                  ];
                  EnvironmentVariables = environment pool;
                  RunAtLoad = true;
                  KeepAlive = true;
                  ThrottleInterval = cfg.throttleInterval;
                  # Builds wait on the daemon's grants, so it runs ahead of them
                  ProcessType = "Interactive";
                };
              };
            }) pools
          );
        };
      };
  };
}
