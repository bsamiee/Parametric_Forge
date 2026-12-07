{
  flake.modules.homeManager.media =
    { pkgFor, ... }:
    {

      # --- [PANDOC] ---------------------------------------------------------------------

      programs.pandoc = {
        enable = true;
        package = pkgFor "pandoc";
        defaults = {
          pdf-engine = "typst";
          wrap = "none";
        };
      };
    };
}
