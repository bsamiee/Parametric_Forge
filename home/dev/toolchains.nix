{ pkgs, ... }:
let
  inherit (pkgs) local;
in
{
  home.packages = [
    # --- [SHELL_TOOLING]
    pkgs.bash
    pkgs.shellcheck
    pkgs.shfmt

    # --- [DATABASES]
    local.sqlite-extended

    # --- [GOOGLE]
    local.gogcli
    local.gemini-api
    local.gam
    local.google-cloud-sdk

    # --- [DEVICES_AND_VMS]
    local.bambu
    local.pdfm-mcp

    # --- [CONTAINER_IMAGES]
    pkgs.dive
    pkgs.regclient.regctl

    # --- [PROTOCOLS]
    pkgs.grpcurl
    pkgs.websocat
    local.wireshark-cli

    # --- [PROFILES_AND_TRACES]
    pkgs.perfetto.tools
    pkgs.samply

    # --- [DEBUGGERS]
    local.lldb
  ];

  # --- [ANTIGRAVITY_REMOTE_CONTROL]
  programs.zsh.initContent = ''
    agy() {
      (($#)) || set -- --remote-control
      command agy "$@"
    }
  '';
}
