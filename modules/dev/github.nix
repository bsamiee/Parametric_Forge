{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      ...
    }:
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

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."gh/config.yml".enable = false;

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Use Home Manager's generated settings as defaults for gh config set.
      local.initialFiles.gh = lib.mkIf config.programs.gh.enable {
        target = "${config.xdg.configHome}/gh/config.yml";
        inherit (config.xdg.configFile."gh/config.yml") source;
      };
    };
}
