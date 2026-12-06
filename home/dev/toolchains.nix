{ pkgs, ... }:
{
  home.packages = with pkgs; [
    # --- [SHELL_TOOLING]
    bash
    shellcheck
    shfmt

    # --- [DATABASES]
    sqlite-extended

    # --- [GOOGLE]
    gogcli-current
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
    perfetto-current
    samply

    # --- [DEBUGGERS]
    (llvmPackages_23.lldb.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        substituteInPlace tools/driver/CMakeLists.txt --replace-fail 'set(LLVM_CODESIGNING_IDENTITY "-")' ""
      '';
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
