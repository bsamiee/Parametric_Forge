{ launchdJob, ... }:
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      zshOrder,
      ...
    }:
    let
      inherit (config.local) host;
      cfg = config.local.buildbroker;

      # --- [PATHS] ----------------------------------------------------------------------

      runtimeDir = "${config.xdg.stateHome}/buildbroker";
      buildbrokerBin = "${config.xdg.dataHome}/buildbroker/bin";

      # --- [BUILDBROKER_PACKAGE] --------------------------------------------------------

      buildbrokerPkg = pkgs.symlinkJoin {
        name = "buildbroker-wrapped";
        paths = [ pkgs.local.buildbroker ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/buildbroker" \
            --set-default BUILDBROKER_RUNTIME_DIR ${lib.escapeShellArg runtimeDir} \
            ${lib.concatMapStringsSep " " lib.escapeShellArg (
              lib.optionals (cfg.jobs != null) [
                "--set-default"
                "BUILDBROKER_JOBS"
                (toString cfg.jobs)
              ]
            )}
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

        # Retained through Wave A; Phase 04 replaces local.agentEnv and programs.zsh below with local.shell.prependPath = [ buildbrokerBin ];
        local.agentEnv = lib.mkAfter ''
          PATH=${buildbrokerBin}:''${PATH//${lib.escape [ "/" ] buildbrokerBin}:/}
        '';

        # --- [PACKAGES]

        home.packages = [
          buildbrokerPkg
          # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
          pkgs.gnumake
        ];

        # --- [BUILDBROKER]

        # tmp_cleaner deletes a running daemon's socket from the default directory in /tmp
        home.sessionVariables = {
          BUILDBROKER_RUNTIME_DIR = runtimeDir;
        }
        // lib.optionalAttrs (cfg.jobs != null) { BUILDBROKER_JOBS = toString cfg.jobs; };

        # --- [CONFIG_FILES]

        xdg.dataFile = lib.listToAttrs (
          map (
            tool:
            lib.nameValuePair "buildbroker/bin/${tool}" {
              executable = true;
              force = true;
              text = ''
                #! /bin/sh
                exec buildbroker run ${tool} "''${@}"
              '';
            }
          ) cfg.wrappedTools
        );

        # --- [LAUNCHD]

        launchd.agents.buildbroker = {
          enable = true;
          config = launchdJob {
            name = "buildbroker";
            argv = [
              buildbroker
              "start"
            ]
            ++ lib.optionals (cfg.jobs != null) [
              "--jobs"
              (toString cfg.jobs)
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

        # --- [ZSH_INIT]

        # Retained through Wave A; deleted in Phase 04 once local.shell.prependPath lands
        programs.zsh = {
          envExtra = lib.mkOrder zshOrder.env.buildbroker ''
            path=(${buildbrokerBin} $path)
          '';

          initContent = lib.mkOrder zshOrder.buildbroker ''
            _buildbroker_path() { path=(${buildbrokerBin} $path) }
            add-zsh-hook chpwd _buildbroker_path
          '';
        };
      };
    };
}
