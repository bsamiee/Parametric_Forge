{
  flake.modules.homeManager.darwin =
    { config, mergeAppJson, ... }:
    {

      # --- [PREFERENCES] ----------------------------------------------------------------

      home.activation.setBambuStudioDeveloperMode = mergeAppJson {
        file = "${config.home.homeDirectory}/Library/Application Support/BambuStudio/BambuStudio.conf";
        exe = baseNameOf config.local.applications.bambuStudio.bins.bambu-studio;
        path = [ "app" ];
        indent = "--tab";
        # Bambu Studio stores the effective slicing mode apart from Developer Mode
        patch = {
          developer_mode = true;
          user_mode = "develop";
          enable_webview_devtools = true;
        };
      };
    };
}
