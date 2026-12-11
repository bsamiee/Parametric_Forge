{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (config.local.theme) roles;
      in
      {

        # --- [DEFINITIONS]

        # parallel caches under XDG only when the directory already exists, else under ~/.parallel
        local.directories."755" = [ "${config.xdg.cacheHome}/parallel" ];

        # --- [PACKAGES]

        home.packages = [

          # --- [FILES_AND_ARCHIVES]

          pkgs._7zz-rar
          pkgs.dua
          pkgs.file
          pkgs.jdupes
          pkgs.ouch
          pkgs.parallel
          pkgs.rsync
          pkgs.xdg-ninja

          # --- [TEXT_AND_DATA]

          pkgs.gawk
          pkgs.local.mq
          pkgs.sd
          pkgs.yq-go

          # --- [NETWORK]

          pkgs.cfspeedtest
          (pkgFor "curl-impersonate")
          pkgs.fping
          pkgs.grpcurl
          pkgs.iperf3
          pkgs.nmap
          pkgs.oha
          pkgs.openssl_4_1
          pkgs.q
          (pkgFor "single-file-cli")
          pkgs.websocat
          (pkgFor "wireshark-cli")
          pkgs.xh

          # --- [CLOUD]

          pkgs.local.deploy-rs
          (pkgFor "doctl")
          (pkgFor "gam")
          pkgs.local.gemini-api
          (pkgs.google-cloud-sdk.withExtraComponents (
            lib.attrVals [ "alpha" "beta" "preview" ] pkgs.google-cloud-sdk.components
          ))
          pkgs.gogcli
          pkgs.local.hostinger
          (pkgFor "powershell")
          (pkgFor "rclone")
          pkgs.ssm-session-manager-plugin
          (pkgFor "tscli")

          # --- [CONTAINERS]

          pkgs.dive
          pkgs.regclient.regctl
        ];

        # --- [AWSCLI]

        programs.awscli = {
          enable = true;
          package = pkgFor "awscli2";
        };
        systemd.user.sessionVariables = {
          inherit (config.home.sessionVariables) AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE;
        };

        # --- [FD]

        programs.fd = {
          enable = true;
          ignores = [ ".git" ];
        };

        # --- [JQ]

        programs.jq = {
          enable = true;
          colors = {
            null = roles.text.muted.sgr;
            false = roles.state.danger.sgr;
            true = roles.state.success.sgr;
            numbers = roles.syntax.number.sgr;
            strings = roles.syntax.string.sgr;
            arrays = roles.text.subtle.sgr;
            objects = roles.text.subtle.sgr;
            objectKeys = "1;${roles.accent.primary.sgr}";
          };
        };

        # --- [RIPGREP]

        programs.ripgrep = {
          enable = true;
          arguments = [
            "--hidden"
            "--glob=!.git"
          ];
        };

        # --- [CONFIG_FILES]

        xdg.configFile = {
          "parallel/will-cite".text = "";
          "xh/config.json".source = (pkgs.formats.json { }).generate "xh-config" {
            default_options = [
              "--follow"
              "--timeout=30"
              "--max-redirects=5"
            ];
          };
        };

        # --- [ACTIVATION]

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

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      { pkgFor, pkgs, ... }:
      {
        home.packages = [

          # --- [3D_PRINTING]

          pkgs.local.bambu

          # --- [SYSTEM_MONITORS]

          (pkgFor "macmon")

          # --- [VIRTUALIZATION]

          pkgs.local.pdfm-mcp
        ];
      };
  };
}
