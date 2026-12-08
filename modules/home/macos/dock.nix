{
  flake.modules.homeManager.darwin =
    { config, ... }:
    {
      targets.darwin.defaults = {

        # --- [DOCK] ---------------------------------------------------------------------

        "com.apple.dock" = {
          tilesize = 28;
          show-recents = false;
          minimize-to-application = true;
          mineffect = "scale";
          launchanim = false;
          mru-spaces = false;
          showAppExposeGestureEnabled = true;
          showMissionControlGestureEnabled = true;
          showDesktopGestureEnabled = true;
          wvous-tl-corner = 1;
          wvous-tr-corner = 1;
          wvous-bl-corner = 1;
          wvous-br-corner = 1;
          enable-spring-load-actions-on-all-items = true;
          persistent-apps = [
            { spacer = { }; }
          ]
          ++ map (name: config.local.applications.${name}.path) [
            "drafts"
            "vscode"
            "arc"
            "chrome"
            "wezterm"
            "chatgpt"
            "antigravity"
            "claude"
            "superhuman"
            "messages"
            "indesign"
            "photoshop"
            "illustrator"
            "acrobat"
            "epic"
          ];
          persistent-others = [ ];
        };

        # --- [WINDOW_MANAGER] -----------------------------------------------------------

        "com.apple.WindowManager" = {
          EnableStandardClickToShowDesktop = false;
          EnableTilingByEdgeDrag = false;
          EnableTopTilingByEdgeDrag = false;
          EnableTilingOptionAccelerator = false;
          EnableTiledWindowMargins = false;
        };

        # --- [GLOBAL_DOMAIN] ------------------------------------------------------------

        NSGlobalDomain = {
          AppleWindowTabbingMode = "manual";
          AppleSpacesSwitchOnActivate = false;
          AppleActionOnDoubleClick = "Maximize";
        };
      };
    };
}
