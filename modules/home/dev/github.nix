{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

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
