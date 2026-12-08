{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      pkgFor,
      ...
    }:
    {

      # --- [AWSCLI] ---------------------------------------------------------------------

      programs.awscli = {
        enable = true;
        package = pkgFor "awscli2";
      };
      systemd.user.sessionVariables = {
        inherit (config.home.sessionVariables) AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.migrateAwsFiles = lib.hm.dag.entryAfter [ "linkGeneration" ] (
        let
          legacyDir = "${config.home.homeDirectory}/.aws";
          inherit (config.programs.awscli) configFile credentialsFile;
          migrate = name: target: ''
            if [[ -f ${lib.escapeShellArg "${legacyDir}/${name}"} && ! -e ${lib.escapeShellArg target} && ! -L ${lib.escapeShellArg target} ]]; then
              run ${lib.getExe' pkgs.coreutils "install"} -d -m 0700 ${lib.escapeShellArg (dirOf target)}
              run ${lib.getExe' pkgs.coreutils "mv"} --update=none -T -- ${lib.escapeShellArg "${legacyDir}/${name}"} ${lib.escapeShellArg target}
            fi
          '';
        in
        ''
          ${migrate "config" configFile}
          ${migrate "credentials" credentialsFile}
          if [[ -d ${lib.escapeShellArg legacyDir} && ! -L ${lib.escapeShellArg legacyDir} ]]; then
            run ${lib.getExe' pkgs.coreutils "rmdir"} --ignore-fail-on-non-empty -- ${lib.escapeShellArg legacyDir}
          fi
        ''
      );
    };
}
