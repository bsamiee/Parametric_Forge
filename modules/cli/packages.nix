let

  # --- [CLOUD_DIRECTORIES] -------------------------------------------------------------

  fileProviderDirectories = [
    "Library/CloudStorage"
    "Library/Mobile Documents"
  ];
in
{
  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit fileProviderDirectories; };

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
        ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin (
          map (dir: "!**/${dir}/**") fileProviderDirectories
        );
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
        config,
        lib,
        pkgFor,
        ...
      }:
      {
        package = lib.mkDefault (pkgFor "xh");
        constructFiles.preferences = {
          relPath = "etc/xh/config.json";
          format = "json";
          value.default_options = [
            "--follow"
            "--timeout=30"
            "--max-redirects=5"
          ];
        };
        envDefault.XH_CONFIG_DIR = dirOf config.constructFiles.preferences.path;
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
      let
        xhDir = "${config.xdg.configHome}/xh";
        xhDefaults = pkgs.wrapped.xh.configuration.constructFiles.preferences.outPath;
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
          (pkgFor "xh")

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
        home.sessionVariables.AWS_CLI_CACHE_DIR = "${config.xdg.cacheHome}/aws/cache";

        # --- [XH]

        local.initialFiles.xh = {
          target = "${xhDir}/config.json";
          source = xhDefaults;
          existing = lib.optional pkgs.stdenv.hostPlatform.isDarwin "${config.home.homeDirectory}/Library/Application Support/xh";
        };

        # --- [FD]

        programs.fd = {
          enable = true;
          ignores = [
            ".git"
          ]
          ++ lib.optionals pkgs.stdenv.hostPlatform.isDarwin (
            map (dir: "**/${dir}/") fileProviderDirectories
          );
        };

        # --- [CONFIG_FILES]

        xdg.configFile."parallel/will-cite".text = "";
      };

    # --- [DARWIN]

    darwin =
      { pkgFor, pkgs, ... }:
      {

        # --- [PACKAGES]

        home.packages = [

          # --- [3D_PRINTING]

          pkgs.local.bambu

          # --- [SYSTEM_MONITORS]

          (pkgFor "macmon")
        ];
      };
  };
}
