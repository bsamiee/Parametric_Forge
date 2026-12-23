{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.gh-token ];

      # --- [GH] -------------------------------------------------------------------------

      programs.gh = {
        enable = true;
        extensions = [ pkgs.gh-actions-lock ];
        settings = {
          git_protocol = "ssh";
          color_labels = "enabled";
          pager = "cat";
          telemetry = "disabled";
          prompt = "disabled";
          spinner = "disabled";
        };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."gh/config.yml".enable = false;

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.initialFiles.gh = {
        target = "${config.xdg.configHome}/gh/config.yml";
        inherit (config.xdg.configFile."gh/config.yml") source;
      };
    };
}
