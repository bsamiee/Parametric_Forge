{ inputs, ... }:
{
  imports = [ inputs.treefmt-nix.flakeModule ];

  perSystem =
    { pkgs, ... }:
    {
      treefmt = {

        # --- [SETTINGS] -----------------------------------------------------------------

        settings = {
          on-unmatched = "warn";
          excludes = [
            ".editorconfig"
            "*.jq"
            "*.md"
            "modules/darwin/Casks/*.rb"
          ];
        };

        # --- [PROGRAMS] -----------------------------------------------------------------

        programs = {
          deadnix = {
            enable = true;
            priority = -15;
          };
          statix = {
            enable = true;
            priority = -10;
          };
          nixf-diagnose = {
            enable = true;
            priority = -5;
          };
          nixfmt.enable = true;
          rustfmt.enable = true;
          ruff-format.enable = true;
          tombi.enable = true;
          shfmt.enable = true;
          shellcheck.enable = true;
          stylua.enable = true;
          oxfmt = {
            enable = true;
            package = pkgs.local.oxfmt;
          };
        };
      };
    };
}
