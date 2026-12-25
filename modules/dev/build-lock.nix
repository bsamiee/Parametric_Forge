{ pythonFor, ... }:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PROGRAM]

      build-lock = pkgs.writeScriptBin "build-lock" ''
        #!${lib.getExe (pythonFor pkgs)} -IS
        ${builtins.replaceStrings [ "@state@" ] [ "${config.xdg.stateHome}/builds" ] (
          builtins.readFile ./build-lock.py
        )}
      '';
      programs = pkgs.linkFarm "build-programs" (
        map
          (name: {
            inherit name;
            path = "${build-lock}/bin/build-lock";
          })
          [
            "cargo"
            "cmake"
            "ctest"
            "dotnet"
            "ninja"
            "nx"
            "pnpm"
            "swift"
            "swiftlint"
            "uv"
            "xcodebuild"
          ]
      );
    in
    {
      home.packages = [ build-lock ];
      home.services.build-lock.process.argv = [
        (lib.getExe' build-lock "build-lock")
        "--serve"
      ];
      launchd.agents.build-lock.config = {
        ProcessType = "Interactive";
        SoftResourceLimits.NumberOfFiles = 65536;
      };
      home.sessionVariables.BUILD_PROGRAMS = "${programs}";
    };
}
