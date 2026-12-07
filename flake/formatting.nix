{ inputs, ... }:
{
  imports = [ inputs.treefmt-nix.flakeModule ];

  perSystem =
    { pkgs, ... }:
    {
      treefmt = {
        settings.on-unmatched = "warn";
        programs = {
          keep-sorted = {
            enable = true;
            priority = -20;
          };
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
          tombi.enable = true;
          shfmt = {
            enable = true;
            simplify = true;
            indent_size = 2;
          };
          shellcheck = {
            enable = true;
            priority = 20;
            extra-checks = [
              "avoid-negated-conditions"
              "avoid-nullary-conditions"
              "check-unassigned-uppercase"
              "deprecate-which"
              "quote-safe-variables"
              "require-double-brackets"
              "useless-use-of-cat"
            ];
          };
          stylua = {
            enable = true;
            settings = {
              indent_type = "Spaces";
              column_width = 150;
            };
          };
          oxfmt = {
            enable = true;
            package = pkgs.local.oxfmt;
          };
        };
      };
    };
}
