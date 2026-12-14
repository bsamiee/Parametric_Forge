{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    {

      # --- [XCODE]

      # Expose the Nix-managed Swift toolchain to Xcode's picker without overriding the default toolchain
      targets.darwin.defaults."com.apple.dt.Xcode" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        DVTExternalToolchainsDir = "${pkgs.local.swift-toolchain}";
      };
      # Clear the legacy global override on existing hosts without touching user-selected toolchains
      local.activationStamps.clearXcodeDefaultToolchainOverride =
        lib.mkIf pkgs.stdenv.hostPlatform.isDarwin
          { };
      home.activation.clearXcodeDefaultToolchainOverride = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          [[ $(/usr/bin/defaults read com.apple.dt.Xcode DVTDefaultToolchainOverrideIdentifer 2>/dev/null || :) != swift ]] \
            || run /usr/bin/defaults delete com.apple.dt.Xcode DVTDefaultToolchainOverrideIdentifer
        ''
      );
    };
}
