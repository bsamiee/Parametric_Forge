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

      runtimeDir = "${config.xdg.stateHome}/buildbroker";
      buildbrokerBin = "${config.xdg.dataHome}/buildbroker/bin";

      # --- [BUILDBROKER_PACKAGE] --------------------------------------------------------

      environment = {
        BUILDBROKER_RUNTIME_DIR = runtimeDir;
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
        '';
      };
      buildbroker = lib.getExe' buildbrokerPkg "buildbroker";

      # --- [WRAPPERS] -------------------------------------------------------------------

      wrappers = pkgs.runCommandLocal "buildbroker-wrappers" { } ''
        mkdir -p "$out"
        export XDG_DATA_HOME="$out"
        ${lib.concatMapStringsSep "\n" (
          tool: "${lib.getExe pkgs.local.buildbroker} add-wrapper ${lib.escapeShellArg tool}"
        ) cfg.wrappedTools}
      '';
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

        local.shell.prependPath = [ buildbrokerBin ];

        # --- [PACKAGES]

        home.packages = [
          buildbrokerPkg
          # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
          pkgs.gnumake
        ];

        # --- [BUILDBROKER]

        # tmp_cleaner deletes a running daemon's socket from the default directory in /tmp
        home.sessionVariables = environment;

        # --- [CONFIG_FILES]

        xdg.dataFile = lib.genAttrs' cfg.wrappedTools (
          tool:
          lib.nameValuePair "buildbroker/bin/${tool}" {
            force = true;
            source = "${wrappers}/buildbroker/bin/${tool}";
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
