{
  flake.modules.homeManager.base =
    { config, ... }:
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners.gh = {
        tier = "fast";
        prune = {
          "${config.xdg.cacheHome}/gh" = 14;
          "${config.xdg.cacheHome}/github-actions" = 14;
        };
      };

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
    };
}
