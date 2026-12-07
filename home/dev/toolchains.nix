{
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (pkgs) local;
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
  llmAgents = inputs.llm-agents.packages.${system};
in
{
  home.packages = [
    # --- [SHELL_TOOLING]
    pkgs.shellcheck
    pkgs.shfmt

    # --- [DATABASES]
    local.sqlite-extended

    # --- [GOOGLE]
    pkgs.gogcli
    local.gemini-api
    local.gam
    (pkgs.google-cloud-sdk.withExtraComponents (
      with pkgs.google-cloud-sdk.components;
      [
        alpha
        beta
        preview
      ]
    ))

    # --- [DEVICES_AND_VMS]
    local.bambu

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
  ]
  ++ lib.optional isDarwin local.pdfm-mcp
  ++ lib.optionals isLinux [
    llmAgents.claude-code
    llmAgents.codex
    llmAgents.antigravity-cli
  ];

  # --- [ANTIGRAVITY_REMOTE_CONTROL]
  programs.zsh.siteFunctions.agy = ''
    (( $# )) || set -- --remote-control
    command agy "$@"
  '';
}
