{
  flake.modules.homeManager = {
    base =
      {
        lib,
        pkgFor,
        pkgs,
        ...
      }:
      {
        # --- [PACKAGES] -------------------------------------------------------------------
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
          (pkgs.google-cloud-sdk.withExtraComponents (
            lib.attrVals [ "alpha" "beta" "preview" ] pkgs.google-cloud-sdk.components
          ))
          pkgs.gogcli
          (pkgFor "hostinger")
          (pkgFor "powershell")
          (pkgFor "rclone")
          pkgs.ssm-session-manager-plugin
          (pkgFor "tscli")

          # --- [CONTAINERS]
          pkgs.dive
          pkgs.regclient.regctl
        ];
      };

    darwin =
      { pkgFor, ... }:
      {
        # --- [DARWIN_PACKAGES] ------------------------------------------------------------
        home.packages = [
          # --- [DEVICES]
          (pkgFor "bambu")

          # --- [SYSTEM_MONITORS]
          (pkgFor "macmon")

          # --- [VIRTUALIZATION]
          (pkgFor "pdfm-mcp")
        ];
      };
  };
}
