{ mkDerived, ... }:
{

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
    { lib, pkgs, ... }:
    let
      installer = pkgs.writeShellApplication {
        name = "xcode-latest";
        runtimeInputs = [
          pkgs.jq
          pkgs.aria2
          pkgs.curl
          pkgs.local.xcodes
        ];
        text = ''
          flag=''${ curl -fsSL https://xcodereleases.com/data.json | jq -er '
            max_by(._versionOrder) | objects | .version.release | objects |
            first((select(has("release")) | "--latest"), "--latest-prerelease")
          '; }
          xcodes install "$flag" --experimental-unxip --empty-trash --select
          /usr/bin/xcodebuild -checkFirstLaunchStatus || sudo /usr/bin/xcodebuild -runFirstLaunch
          /usr/bin/xcrun metal --version >/dev/null 2>&1 || /usr/bin/xcodebuild -downloadComponent MetalToolchain
        '';
      };
    in
    {

      # --- [OPTIONS]

      options.local.xcode.installer = mkDerived lib.types.package installer;

      # --- [PACKAGES]

      config.environment.systemPackages = [ installer ];
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.dev =
    { lib, pkgs, ... }:
    {

      targets.darwin.defaults."com.apple.dt.Xcode" = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        DVTExternalToolchainsDir = "${pkgs.local.swift-toolchain}";
      };
      local.activationStamps.xcrunCache = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        key = "${pkgs.local.swift-toolchain}";
      };
      home.activation = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        xcrunCache = lib.hm.dag.entryAfter [ "writeBoundary" ] "run /usr/bin/xcrun --kill-cache";
      };
    };
}
