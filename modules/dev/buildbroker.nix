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

        # --- [BUILDBROKER_PACKAGE]

        environment = {
          # Daemon socket stays outside the temporary-directory cleaner
          BUILDBROKER_RUNTIME_DIR = cfg.runtimeDir;
          BUILDBROKER_WRAPPER_SUBDIR = cfg.wrapperSubdir;
        }
        // lib.optionalAttrs (cfg.jobs != null) {
          BUILDBROKER_JOBS = toString cfg.jobs;
        };
        # Tool wrappers exec buildbroker run directly, in place of upstream's /bin/sh scripts
        buildbrokerPkg = pkgs.symlinkJoin {
          name = "buildbroker-wrapped";
          paths = [ pkgs.local.buildbroker ];
          nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
          postBuild =
            let
              defaults = lib.concatMapAttrsStringSep " " (
                name: value: "--set-default ${name} ${lib.escapeShellArg value}"
              ) environment;
            in
            ''
              wrapProgram "$out/bin/buildbroker" ${defaults}
              mkdir -p "$out/share/${cfg.wrapperSubdir}"
            ''
            + lib.concatMapStrings (tool: ''
              makeBinaryWrapper ${lib.getExe pkgs.local.buildbroker} "$out/share/${cfg.wrapperSubdir}/${tool}" ${defaults} --add-flags "run ${tool}"
            '') cfg.tools;
        };
      in
      {

        # --- [OPTIONS]

        options.local.buildbroker = {
          runtimeDir = mkOption {
            type = types.str;
            default = "${config.xdg.stateHome}/buildbroker";
            description = "Runtime directory for the buildbroker control socket, token FIFO, and locks.";
          };
          jobs = mkOption {
            type = types.nullOr types.ints.positive;
            default = config.local.host.cores;
            description = "Maximum concurrent jobserver tokens shared across local builds.";
          };
          tools = mkOption {
            type = types.listOf types.str;
            default = [
              "cargo"
              "make"
              "ninja"
            ];
            description = "Jobserver-capable build tools wrapped under the user profile.";
          };
          wrapperSubdir = mkOption {
            type = types.str;
            default = "buildbroker/bin";
            description = "Subdirectory under share/ where wrapped tool shims are installed.";
          };
          throttleInterval = mkOption {
            type = types.ints.positive;
            default = 5;
            description = "Minimum seconds between launchd restarts of the foreground buildbroker service.";
          };
        };

        config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

          # --- [DEFINITIONS]

          local.shell.prependPath = [ "${config.home.profileDirectory}/share/${cfg.wrapperSubdir}" ];

          # --- [PACKAGES]

          home.packages = [
            buildbrokerPkg
            # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
            pkgs.gnumake
          ];

          # --- [LAUNCHD]

          # Foreground serve stays supervised by launchd and cleanly recreates the pool on capacity changes
          launchd.agents.buildbroker = {
            enable = true;
            config = {
              ProgramArguments = [
                (lib.getExe' buildbrokerPkg "buildbroker")
                "serve"
              ];
              RunAtLoad = true;
              KeepAlive = true;
              ThrottleInterval = cfg.throttleInterval;
              # Builds wait on the daemon's grants, so it runs ahead of them
              ProcessType = "Interactive";
            };
          };
        };
      };
  };
}
