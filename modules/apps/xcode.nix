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
      # xcrun keeps resolving a rebuilt toolchain of the same bundle id to the store path it saw first
      local.activationStamps.xcrunCache = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        key = "${pkgs.local.swift-toolchain}";
      };
      home.activation = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        xcrunCache = lib.hm.dag.entryAfter [ "writeBoundary" ] "run /usr/bin/xcrun --kill-cache";
      };
    };
}
