{
  flake.modules.homeManager.media =
    {
      config,
      lib,
      pkgFor,
      ...
    }:
    let
      inherit (config.local) host;
    in
    {
      # --- [GALLERY_DL] -----------------------------------------------------------------
      programs.gallery-dl = {
        enable = true;
        package = pkgFor "gallery-dl";
        settings = {
          extractor =
            lib.optionalAttrs host.isDarwin {
              cookies = [
                "chrome"
                "Default"
              ];
            }
            // {
              postprocessors = [ { name = "metadata"; } ];
            };
          output.jsonl = true;
        };
      };
    };
}
