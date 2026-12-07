{
  flake.modules.homeManager = {
    base =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
        gcloud =
          let
            c = pkgs.google-cloud-sdk.components;
          in
          pkgs.google-cloud-sdk.withExtraComponents [
            c.alpha
            c.beta
            c.preview
          ];
      in
      {
        # --- [PACKAGES] -----------------------------------------------------------------
        home.packages = [
          # --- [FILES_AND_ARCHIVES]
          pkgs._7zz-rar
          pkgs.dua
          pkgs.file
          pkgs.jdupes
          pkgs.ouch
          pkgs.rsync
          pkgs.xdg-ninja

          # --- [TEXT_AND_DATA]
          pkgs.gawk
          (pkgFor "mq")
          pkgs.sd
          pkgs.yq-go

          # --- [NETWORK]
          (pkgFor "curl-impersonate")
          pkgs.grpcurl
          pkgs.oha
          pkgs.openssl_4_1
          (pkgFor "single-file-cli")
          pkgs.websocat
          (pkgFor "wireshark-cli")

          # --- [CLOUD]
          (pkgFor "doctl")
          (pkgFor "gam")
          (pkgFor "gemini-api")
          gcloud
          pkgs.gogcli
          (pkgFor "hostinger")
          (pkgFor "powershell")
          (pkgFor "rclone")
          pkgs.ssm-session-manager-plugin
          (pkgFor "tscli")

          # --- [CONTAINERS]
          pkgs.dive
          pkgs.regclient.regctl
        ]
        ++ lib.optionals isDarwin [
          # --- [SYSTEM_MONITORS]
          (pkgFor "macmon")
        ];
      };

    darwin =
      { pkgFor, ... }:
      {
        # --- [DARWIN_PACKAGES] ----------------------------------------------------------
        home.packages = [
          # --- [DEVICES]
          (pkgFor "bambu")

          # --- [VIRTUALIZATION]
          (pkgFor "pdfm-mcp")
        ];
      };
  };
}
