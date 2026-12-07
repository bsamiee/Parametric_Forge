{
  flake.modules.homeManager.darwin =
    { config, ... }:
    let
      apps = config.local.applications;
    in
    {
      # --- [DOCK] -----------------------------------------------------------------------
      targets.darwin.defaults."com.apple.dock" = {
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
        ++ map (name: apps.${name}.path) [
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
    };
}
