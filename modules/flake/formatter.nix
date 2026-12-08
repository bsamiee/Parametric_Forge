{ inputs, ... }:
{
  imports = [ inputs.treefmt-nix.flakeModule ];

  perSystem =
    { pkgs, ... }:
    {

      # --- [SETTINGS] -------------------------------------------------------------------

      treefmt.settings = {
        formatter = {
          ruff-check.options = [
            "--fix-only"
            "--no-cache"
          ];
          ruff-check.stdin-options = [
            "check"
            "--fix-only"
            "--quiet"
            "--no-cache"
            "--stdin-filename"
            "$path"
            "-"
          ];
          ruff-format.stdin-options = [
            "format"
            "--stdin-filename"
            "$path"
            "-"
          ];
        };
        on-unmatched = "fatal";
        excludes = [
          ".editorconfig"
          "*.jq"
          "*.md"
          "modules/darwin/Casks/*.rb"
        ];
      };

      # --- [PROGRAMS] -------------------------------------------------------------------

      treefmt.programs = {
        deadnix = {
          enable = true;
          priority = -15;
        };
        statix = {
          enable = true;
          priority = -10;
          disabled-lints = (pkgs.lib.importTOML ../../statix.toml).disabled;
        };
        nixf-diagnose = {
          enable = true;
          priority = -5;
        };
        nixfmt.enable = true;
        rustfmt.enable = true;
        ruff-check = {
          enable = true;
          priority = -5;
        };
        ruff-format.enable = true;
        tombi.enable = true;
        stylua.enable = true;
        oxfmt = {
          enable = true;
          package = pkgs.local.oxfmt;
        };
      };
    };
}
