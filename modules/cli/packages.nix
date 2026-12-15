let

  # --- [CLOUD_DIRECTORIES] --------------------------------------------------------------

  fileProviderDirectories = [
    "Library/CloudStorage"
    "Library/Mobile Documents"
  ];
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit fileProviderDirectories; };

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
        inherit (config.local.theme) roles;
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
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
          (pkgFor "xh")

          # --- [CLOUD]

          (pkgFor "doctl")
          (pkgFor "gam")
          (pkgs.google-cloud-sdk.withExtraComponents (
            lib.attrVals [ "alpha" "beta" "preview" ] pkgs.google-cloud-sdk.components
          ))
          pkgs.gogcli
          pkgs.local.hostinger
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
        home.sessionVariables.AWS_LOGIN_CACHE_DIRECTORY = "${config.xdg.cacheHome}/aws/login";

        # --- [JQ]

        programs.jq = {
          enable = true;
          package = pkgFor "jq";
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

        # Darwin negative cloud-storage globs keep --follow off so ~/OneDrive* and ~/* - Google Drive symlinks never hydrate
        programs.ripgrep = {
          enable = true;
          package = pkgFor "ripgrep";
          arguments = [
            "--hidden"
            "--glob=!.git"
          ]
          ++ lib.optionals isDarwin (map (dir: "--glob=!**/${dir}/**") fileProviderDirectories);
        };

        # --- [XH]

        # xh reads any stdin that is no terminal as a request body: an empty one turns a bare GET into POST, an open pipe blocks,
        # and request items abort, in every script and agent shell. Callers piping a body pass --no-ignore-stdin
        home.sessionVariables.XH_CONFIG_DIR = "${config.xdg.configHome}/xh";
        xdg.configFile."xh/config.json".text = builtins.toJSON {
          default_options = [
            "--follow"
            "--ignore-stdin"
            "--timeout=30"
            "--max-redirects=5"
          ];
        };

        # --- [FD]

        programs.fd = {
          enable = true;
          ignores = [
            ".git"
          ]
          ++ lib.optionals isDarwin (map (dir: "**/${dir}/") fileProviderDirectories);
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
