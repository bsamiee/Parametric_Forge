_: {
  perSystem =
    { pkgs, ... }:
    {
      treefmt = {
        settings.excludes = [
          "overlays/generated.nix"
          "overlays/generated.json"
        ];
        programs = {
          nixfmt.enable = true;
          deadnix.enable = true;
          statix.enable = true;
          nixf-diagnose = {
            enable = true;
            variableLookup = true;
          };
          rustfmt.enable = true;
          tombi.enable = true;
          shellcheck.enable = true;
          shfmt = {
            enable = true;
            simplify = true;
            indent_size = 2;
          };
          stylua = {
            enable = true;
            settings = {
              indent_type = "Spaces";
              indent_width = 4;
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
