{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.theme) palette;

      # --- [PATHS] ----------------------------------------------------------------------

      configFile = "${config.xdg.configHome}/tlrc/config.toml";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.tldr = {
        weekly = true;
        text = ''
          ${lib.getExe pkgs.tlrc} --config ${lib.escapeShellArg configFile} --update >/dev/null 2>&1 || status=$?
        '';
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.tlrc ];

      # --- [TLRC] -----------------------------------------------------------------------

      # macOS tlrc reads ~/Library/Application Support, never XDG
      home.sessionVariables = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin { TLRC_CONFIG = configFile; };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      home.file.${configFile}.source = (pkgs.formats.toml { }).generate "tlrc-config.toml" {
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
