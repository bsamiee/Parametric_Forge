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
            "modules/darwin/Casks/*.rb"
          ];
          formatter.ruff-format.options = [
            "--isolated"
            "--target-version"
            "py315"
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
          ruff-format = {
            enable = true;
            lineLength = 150;
          };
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
