{

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    {

      # --- [XCODE]

      # Xcode lists the bundles of DVTExternalToolchainsDir and selects the one whose Info.plist declares the `swift` alias
      targets.darwin.defaults."com.apple.dt.Xcode" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        DVTExternalToolchainsDir = "${pkgs.local.swift-toolchain}";
        DVTDefaultToolchainOverrideIdentifer = "swift";
      };
    };
}
