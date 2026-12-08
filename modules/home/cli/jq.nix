{
  flake.modules.homeManager.base =
    { config, ... }:
    let
      inherit (config.local.theme) roles;
    in
    {

      # --- [JQ] -------------------------------------------------------------------------

      programs.jq = {
        enable = true;
        colors = {
          null = roles.text.muted.sgr;
          false = roles.state.danger.sgr;
          true = roles.state.success.sgr;
          numbers = roles.syntax.number.sgr;
          strings = roles.syntax.string.sgr;
          arrays = roles.text.subtle.sgr;
          objects = roles.text.subtle.sgr;
          objectKeys = "1;${roles.accent.primary.sgr}";
        };
      };
    };
}
