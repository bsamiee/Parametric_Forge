{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      wrapperDir = "buildbroker/bin";

      # --- [BUILDBROKER_PACKAGE] --------------------------------------------------------

      environment = {
        # Daemon socket stays outside the temporary-directory cleaner
        BUILDBROKER_RUNTIME_DIR = "${config.xdg.stateHome}/buildbroker";
      }
      // lib.optionalAttrs (config.local.host.cores != null) {
        BUILDBROKER_JOBS = toString config.local.host.cores;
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
            mkdir -p "$out/share/${wrapperDir}"
          ''
          +
            lib.concatMapStrings
              (tool: ''
                makeBinaryWrapper ${lib.getExe pkgs.local.buildbroker} "$out/share/${wrapperDir}/${tool}" ${defaults} --add-flags "run ${tool}"
              '')
              [
                "cargo"
                "make"
                "ninja"
              ];
      };
    in
    {

      config = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

        # --- [DEFINITIONS]

        local.shell.prependPath = [ "${config.home.profileDirectory}/share/${wrapperDir}" ];

        # --- [PACKAGES]

        home.packages = [
          buildbrokerPkg
          # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
          pkgs.gnumake
        ];

        # --- [LAUNCHD]

        launchd.agents.buildbroker = {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe' buildbrokerPkg "buildbroker")
              "start"
            ];
            # start detaches the daemon and exits; a build finding none starts one itself
            RunAtLoad = true;
            # Builds wait on the daemon's grants, so it runs ahead of them
            ProcessType = "Interactive";
          };
        };
      };
    };
}
