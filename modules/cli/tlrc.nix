{
  flake.modules.homeManager.base =
    {
      config,
      pkgFor,
      pkgs,
      ...
    }:
    let
      hex = config.local.theme.hexOf config.local.theme.palette;
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ (pkgFor "tlrc") ];

      # --- [TLRC] -----------------------------------------------------------------------

      # A stable path outlives the store generation a long-lived shell exported, where tlrc falls back to Library folders on a missing file
      home.sessionVariables.TLRC_CONFIG = "${config.xdg.configHome}/tlrc/config.toml";
      xdg.configFile."tlrc/config.toml".source = (
        (pkgs.formats.toml { }).generate "tlrc-config.toml" {
          cache.dir = "${config.xdg.cacheHome}/tlrc";
          output = {
            show_hyphens = true;
            compact = true;
          };
          # Style tables reset unset bold/italic to false, not to tlrc's own default
          style = {
            title = {
              color.hex = hex.magenta;
              bold = true;
            };
            description.color.hex = hex.purple;
            bullet.color.hex = hex.green;
            example.color.hex = hex.cyan;
            url = {
              color.hex = hex.orange;
              italic = true;
            };
            inline_code = {
              color.hex = hex.yellow;
              italic = true;
            };
            placeholder = {
              color.hex = hex.red;
              italic = true;
            };
          };
        }
      );
    };
}
