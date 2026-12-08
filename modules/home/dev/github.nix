{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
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

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        pkgs.actionlint
        pkgs.jactionlint
        pkgs.zizmor
      ];

      # --- [GH] -------------------------------------------------------------------------

      programs.gh = {
        enable = true;
        settings = {
          git_protocol = "ssh";
          pager = "cat";
          telemetry = "disabled";
          prompt = "disabled";
          spinner = "disabled";
        };
      };
    };
}
