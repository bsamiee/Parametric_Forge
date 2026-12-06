_: {
  perSystem =
    { pkgs, ... }:
    {
      treefmt = {
        settings.excludes = [
          "overlays/generated.nix"
          "overlays/generated.json"
          "overlays/sha256-*/**"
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
            package = pkgs.oxfmt-current;
          };
        };
      };
    };
}
