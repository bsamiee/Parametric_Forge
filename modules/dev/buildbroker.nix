{ launchdJob, ... }:
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      cfg = config.local.buildbroker;

      # --- [PATHS] ----------------------------------------------------------------------

      wrapperDir = "buildbroker/bin";

      # --- [BUILDBROKER_PACKAGE] --------------------------------------------------------

      environment = {
        # Keep the daemon's socket outside the temporary-directory cleaner's scope.
        BUILDBROKER_RUNTIME_DIR = "${config.xdg.stateHome}/buildbroker";
      }
      // lib.optionalAttrs (cfg.jobs != null) {
        BUILDBROKER_JOBS = toString cfg.jobs;
      };
      buildbrokerPkg = pkgs.symlinkJoin {
        name = "buildbroker-wrapped";
        paths = [ pkgs.local.buildbroker ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/buildbroker" ${
            lib.concatMapAttrsStringSep " " (
              name: value:
              lib.escapeShellArgs [
                "--set-default"
                name
                value
              ]
            ) environment
          }

          ${lib.concatMapStrings (tool: ''
            XDG_DATA_HOME="$out/share" PATH="$out/share/${wrapperDir}:$PATH" \
              ${lib.getExe pkgs.local.buildbroker} add-wrapper ${lib.escapeShellArg tool}
          '') cfg.wrappedTools}
        '';
      };
      buildbroker = lib.getExe' buildbrokerPkg "buildbroker";
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.buildbroker = {
        enable = lib.mkOption {
          type = lib.types.bool;
          default = pkgs.stdenv.hostPlatform.isDarwin;
        };
        jobs = lib.mkOption {
          type = lib.types.nullOr lib.types.ints.positive;
          default = null;
        };
        wrappedTools = lib.mkOption {
          type = lib.types.listOf lib.types.str;
          default = [
            "cargo"
            "make"
            "ninja"
          ];
        };
      };

      config = lib.mkIf (pkgs.stdenv.hostPlatform.isDarwin && cfg.enable) {

        # --- [DEFINITIONS]

        local.shell.prependPath = [ "${config.xdg.dataHome}/${wrapperDir}" ];

        # --- [PACKAGES]

        home.packages = [
          buildbrokerPkg
          # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
          pkgs.gnumake
        ];

        # --- [BUILDBROKER]

        home.sessionVariables = environment;

        # --- [CONFIG_FILES]

        xdg.dataFile = lib.genAttrs' cfg.wrappedTools (
          tool:
          lib.nameValuePair "${wrapperDir}/${tool}" {
            force = true;
            source = "${buildbrokerPkg}/share/${wrapperDir}/${tool}";
          }
        );

        # --- [LAUNCHD]

        launchd.agents.buildbroker = {
          enable = true;
          config = launchdJob {
            name = "buildbroker";
            argv = [
              buildbroker
              "start"
            ];
            logDir = "${host.logDir}/launchd";
            extra = {
              # Detaches its daemon and exits, as a build finding none starts one itself
              RunAtLoad = true;
              # Builds wait on the daemon's grants, so it runs ahead of them
              ProcessType = "Interactive";
            };
          };
        };
      };
    };
}
