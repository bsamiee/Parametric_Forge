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

        pools = lib.mapAttrsToList (name: pool: pool // { program = "buildbroker-${name}"; }) cfg.pools;
        settings = pool: {
          # Daemon socket stays outside the temporary-directory cleaner
          BUILDBROKER_RUNTIME_DIR = pool.runtimeDir;
          BUILDBROKER_WRAPPER_SUBDIR = cfg.wrapperSubdir;
          BUILDBROKER_JOBS = toString pool.jobs;
          # A build killed while its compilers run would take shared job tokens with it, so each tool schedules its own jobs
          BUILDBROKER_JOBSERVER = "0";
          # launchd alone starts the daemon, and a build waits out its restart
          BUILDBROKER_SUPERVISED = toString (cfg.throttleInterval * 3);
        };
        pinned =
          pool:
          lib.concatMapAttrsStringSep " " (name: value: "--set ${name} ${lib.escapeShellArg value}") (
            settings pool
          );

        # --- [BUILDBROKER_PACKAGE]

        # Tool wrappers exec buildbroker run directly, in place of upstream's /bin/sh scripts
        # Each pool's command and wrappers are pinned to it, and a nested run uses the admission an ancestor in its own pool holds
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
              makeBinaryWrapper ${lib.getExe pkgs.local.buildbroker} "$out/bin/${pool.program}" ${pinned pool}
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
          pools = mkOption {
            type = types.attrsOf (
              types.submodule (
                { name, ... }:
                {
                  options = {
                    tools = mkOption {
                      type = types.listOf types.str;
                      description = "Tools whose build subcommands take one of this pool's slots per run.";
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
              # Each tool spreads one build over every core, so every session's builds run one after another
              builds.tools = [
                "cargo"
                "dotnet"
                "make"
                "ninja"
                "swift"
                "swiftlint"
                "xcodebuild"
              ];
              # One task graph at a time, whose build tools then take the slot above
              nx.tools = [ "nx" ];
            };
            description = "Queues every session on the Mac shares, each run by its own buildbroker-<name> agent and command.";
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
            pkgs.gnumake
          ];

          # --- [LAUNCHD]

          # Foreground serve stays supervised by launchd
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
                  EnvironmentVariables = settings pool;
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
