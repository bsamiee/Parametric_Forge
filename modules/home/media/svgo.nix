{
  flake.modules.homeManager.media =
    { pkgFor, pkgs, ... }:
    {

      # --- [SVGO] -----------------------------------------------------------------------

      home.packages = [
        (import ./_wrapper.nix pkgs {
          package = pkgFor "svgo";
          args = [
            "--add-flags"
            "--config ${./svgo.config.mjs}"
          ];
        })
      ];
    };
}
