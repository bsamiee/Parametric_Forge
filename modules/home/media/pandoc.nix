{
  flake.modules.homeManager.media =
    {
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    {

      # --- [PANDOC] ---------------------------------------------------------------------

      programs.pandoc = {
        enable = true;
        package = pkgFor "pandoc";
        defaults = {
          pdf-engine = lib.getExe pkgs.typst;
          wrap = "none";
        };
      };
    };
}
