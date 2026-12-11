{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers = {
    jq =
      {
        lib,
        pkgFor,
        theme,
        ...
      }:
      let
        inherit (theme) roles;
      in
      {
        package = lib.mkDefault (pkgFor "jq");
        envDefault.JQ_COLORS = lib.concatStringsSep ":" [
          roles.text.muted.sgr
          roles.state.danger.sgr
          roles.state.success.sgr
          roles.syntax.number.sgr
          roles.syntax.string.sgr
          roles.text.subtle.sgr
          roles.text.subtle.sgr
          "1;${roles.accent.primary.sgr}"
        ];
      };

    # Darwin negative cloud-storage globs keep --follow off so ~/OneDrive* and ~/* - Google Drive symlinks never hydrate
    ripgrep =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        globs = [
          "!.git"
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
          "!Library/CloudStorage/**"
          "!Library/Mobile Documents/**"
          "!**/Library/CloudStorage/**"
          "!**/Library/Mobile Documents/**"
        ];
      in
      {
        package = lib.mkDefault (pkgFor "ripgrep");
        constructFiles.ripgreprc = {
          relPath = "etc/ripgreprc";
          content = lib.concatLines ([ "--hidden" ] ++ map (g: "--glob=${g}") globs);
        };
        envDefault.RIPGREP_CONFIG_PATH = "${placeholder "out"}/etc/ripgreprc";
      };

    xh =
      {
        formatFile,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "xh");
        envDefault.XH_CONFIG_DIR = pkgs.linkFarm "xh-config" {
          "config.json" = formatFile "json" pkgs "config.json" {
            default_options = [
              "--follow"
              "--timeout=30"
              "--max-redirects=5"
            ];
          };
        };
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        pkgFor,
        pkgs,
        ...
      }:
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
          pkgs.wrapped.jq
          pkgs.local.mq
          pkgs.wrapped.ripgrep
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
          pkgs.wrapped.xh

          # --- [CLOUD]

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

        # --- [CONFIG_FILES]

        xdg.configFile."parallel/will-cite".text = "";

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

    # --- [DARWIN]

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
