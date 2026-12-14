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
    };
}
