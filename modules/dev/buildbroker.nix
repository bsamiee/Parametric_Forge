{ aspects, ... }:
let
  wrapperSubdir = "buildbroker/bin";
  throttleInterval = 5;

  # --- [POOLS] --------------------------------------------------------------------------

  # One Nx graph can run its own build tools while sharing the build queue with every shell.
  pools = {
    buildbroker-builds = [
      "cargo"
      "dotnet"
      "make"
      "ninja"
      "swift"
      "swiftlint"
      "xcodebuild"
    ];
    buildbroker-nx = [ "nx" ];
  };
in
{
  flake.modules = {

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin = {
      dev.environment.pathsToLink = [ "/share/${wrapperSubdir}" ];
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
        broker = lib.getExe pkgs.local.buildbroker;
        wrappers = pkgs.symlinkJoin {
          name = "buildbroker-wrapped";
          paths = [ pkgs.local.buildbroker ];
          nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
          postBuild = ''
            mkdir -p "$out/share/${wrapperSubdir}"
          ''
          + lib.concatMapAttrsStringSep "\n" (
            name: tools:
            let
              # A run takes the whole slot and leaves each compiler its own jobserver.
              settings =
                lib.concatMapAttrsStringSep " " (key: value: "--set ${key} ${lib.escapeShellArg value}")
                  {
                    BUILDBROKER_RUNTIME_DIR = "${config.xdg.stateHome}/${name}";
                    BUILDBROKER_WRAPPER_SUBDIR = wrapperSubdir;
                    BUILDBROKER_JOBS = "1";
                    BUILDBROKER_JOBSERVER = "0";
                    BUILDBROKER_SUPERVISED = toString (throttleInterval * 3);
                  };
            in
            ''
              makeBinaryWrapper ${broker} "$out/bin/${name}" ${settings}
            ''
            + lib.concatMapStrings (tool: ''
              makeBinaryWrapper ${broker} "$out/share/${wrapperSubdir}/${tool}" ${settings} --add-flags "run ${tool}"
            '') tools
          ) pools;
        };
      in
      lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

        # --- [PACKAGES]

        local.shell.prependPath = [ "${config.home.profileDirectory}/share/${wrapperSubdir}" ];
        home.packages = [
          wrappers
          pkgs.gnumake
        ];

        # --- [LAUNCHD]

        launchd.agents = lib.mapAttrs (name: _: {
          enable = true;
          config = {
            ProgramArguments = [
              (lib.getExe' wrappers name)
              "serve"
            ];
            KeepAlive = true;
            ThrottleInterval = throttleInterval;
            ProcessType = "Interactive";
          };
        }) pools;
      };
  };
}
