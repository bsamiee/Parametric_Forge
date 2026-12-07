{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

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

      # --- [ACTIONS_LINTERS] ------------------------------------------------------------

      home.packages = [
        pkgs.actionlint
        pkgs.jactionlint
        pkgs.zizmor
      ];
    };
}
