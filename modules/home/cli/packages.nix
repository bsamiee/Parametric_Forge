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
      };

    darwin =
      { pkgFor, pkgs, ... }:
      {

        # --- [DARWIN_PACKAGES] ----------------------------------------------------------

        home.packages = [

          # --- [DEVICES]

          pkgs.local.bambu

          # --- [SYSTEM_MONITORS]

          (pkgFor "macmon")

          # --- [VIRTUALIZATION]

          pkgs.local.pdfm-mcp
        ];
      };
  };
}
