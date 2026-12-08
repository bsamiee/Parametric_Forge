{
  flake.modules.homeManager.media =
    { pkgFor, ... }:
    {

      # --- [GALLERY_DL] -----------------------------------------------------------------

      programs.gallery-dl = {
        enable = true;
        package = pkgFor "gallery-dl";
        settings = {
          extractor = {
            cookies = [
              "chrome"
              "Default"
            ];
            postprocessors = [
              { name = "metadata"; }
              {
                name = "metadata";
                event = "skip";
                skip = true;
              }
            ];
          };
          output.jsonl = true;
        };
      };
    };
}
