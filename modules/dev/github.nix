{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners.gh.prune = {
        "${config.xdg.cacheHome}/gh" = 14;
        "${config.xdg.cacheHome}/github-actions" = 14;
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.gh-token ];

      # --- [GH] -------------------------------------------------------------------------

      programs.gh = {
        enable = true;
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

      # gh config set edits a writable copy seeded from the Home Manager settings
      local.initialFiles.gh = {
        target = "${config.xdg.configHome}/gh/config.yml";
        inherit (config.xdg.configFile."gh/config.yml") source;
      };
    };
}
