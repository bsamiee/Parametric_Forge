{
  flake.modules.homeManager.base =
    { config, ... }:
    {

      # --- [JQ] -------------------------------------------------------------------------

      programs.jq = {
        enable = true;
        colors = config.local.theme.projections.jqColors;
      };
    };
}
