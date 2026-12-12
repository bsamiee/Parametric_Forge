{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.tlrc =
    {
      formatFile,
      lib,
      pkgFor,
      pkgs,
      theme,
      ...
    }:
    let
      hex = theme.hexOf theme.palette;
    in
    {
      package = lib.mkDefault (pkgFor "tlrc");
      envDefault.TLRC_CONFIG = formatFile "toml" pkgs "tlrc-config.toml" {
        cache.dir = "~/.cache/tlrc";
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
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.tlrc ];
    };
}
