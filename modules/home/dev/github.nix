{
  flake.modules.homeManager.base =
    { config, lib, ... }:
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.gh = {
        weekly = true;
        text = ''
          prune 14 ${
            lib.escapeShellArgs [
              "${config.xdg.cacheHome}/gh"
              "${config.xdg.cacheHome}/github-actions"
            ]
          }
        '';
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
