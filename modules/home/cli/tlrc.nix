{
  flake.modules.homeManager.base =
    {
      config,
      pkgs,
      ...
    }:
    let
      inherit (config.local.theme) palette;
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.tlrc ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."tlrc/config.toml".source = (pkgs.formats.toml { }).generate "tlrc-config.toml" {
        cache = {
          dir = "${config.xdg.cacheHome}/tlrc";
          auto_update = false;
        };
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
}
