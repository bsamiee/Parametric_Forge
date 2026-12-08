{
  flake.modules.homeManager.darwin =
    { config, mergeAppJson, ... }:
    {

      # --- [PREFERENCES] ----------------------------------------------------------------

      home.activation.setOrcaSlicerDeveloperMode = mergeAppJson {
        file = "${config.home.homeDirectory}/Library/Application Support/OrcaSlicer/OrcaSlicer.conf";
        exe = baseNameOf config.local.applications.orcaSlicer.bins.orca-slicer;
        path = [ "app" ];
        indent = "--tab";
        patch = {
          developer_mode = true;
          show_unsupported_presets = true;
          enable_cad_feature = true;
          mcp_enabled = true;
        };
      };
    };
}
