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
      wrappedTools = [
        "cargo"
        "make"
        "ninja"
      ];

      # --- [BUILDBROKER_PACKAGE] --------------------------------------------------------

      environment = {
        # Daemon socket stays outside the temporary-directory cleaner
        BUILDBROKER_RUNTIME_DIR = "${config.xdg.stateHome}/buildbroker";
      }
      // lib.optionalAttrs (config.local.host.cores != null) {
        BUILDBROKER_JOBS = toString config.local.host.cores;
      };
      buildbrokerPkg = pkgs.symlinkJoin {
        name = "buildbroker-wrapped";
        paths = [ pkgs.local.buildbroker ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild = ''
          wrapProgram "$out/bin/buildbroker" ${
            lib.concatMapAttrsStringSep " " (
              name: value: "--set-default ${name} ${lib.escapeShellArg value}"
            ) environment
          }

          ${lib.concatMapStrings (tool: ''
            XDG_DATA_HOME="$out/share" PATH="$out/share/${wrapperDir}:$PATH" \
              ${lib.getExe pkgs.local.buildbroker} add-wrapper ${lib.escapeShellArg tool}
          '') wrappedTools}
        '';
      };
      buildbroker = lib.getExe' buildbrokerPkg "buildbroker";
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
              buildbroker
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
