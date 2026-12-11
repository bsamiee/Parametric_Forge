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
      inherit (theme) palette;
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
            color.hex = palette.magenta.hex;
            bold = true;
          };
          description.color.hex = palette.purple.hex;
          bullet.color.hex = palette.green.hex;
          example.color.hex = palette.cyan.hex;
          url = {
            color.hex = palette.orange.hex;
            italic = true;
          };
          inline_code = {
            color.hex = palette.yellow.hex;
            italic = true;
          };
          placeholder = {
            color.hex = palette.red.hex;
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
