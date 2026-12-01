{pkgs, ...}: {
  home.packages = with pkgs; [
    # --- [SHELL_TOOLING]
    bash
    shellcheck
    shfmt

    # --- [GOOGLE]
    gogcli
    gemini-api
    gam-current
    google-cloud-sdk-current

    # --- [DEVICES_AND_VMS]
    bambu
    pdfm-mcp

    # --- [CONTAINER_IMAGES]
    dive
    regclient.regctl

    # --- [PROTOCOLS]
    grpcurl
    websocat
    wireshark-cli-current

    # --- [PROFILES_AND_TRACES]
    perfetto
    samply

    # --- [DEBUGGERS]
    (llvmPackages_23.lldb.overrideAttrs (old: {
      cmakeFlags = old.cmakeFlags ++ [(lib.cmakeFeature "LLDB_CODESIGN_IDENTITY" "")];
      doInstallCheck = false;
    }))
  ];

  # --- [ANTIGRAVITY_REMOTE_CONTROL]
  programs.zsh.initContent = ''
    agy() {
      (($#)) || set -- --remote-control
      command agy "$@"
    }
  '';
}
