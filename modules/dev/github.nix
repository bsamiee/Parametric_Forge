{ secretName, ... }:
{
  flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      opnix = config.programs.onepassword-secrets;
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.gh-token ];

      # --- [GH] -------------------------------------------------------------------------

      programs.gh = {
        enable = true;
        extensions = [ pkgs.gh-actions-lock ];
        settings = {
          git_protocol = "ssh";
          color_labels = "enabled";
          pager = "cat";
          telemetry = "disabled";
          prompt = "disabled";
          spinner = "disabled";
        };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."gh/config.yml".enable = false;
      programs.onepassword-secrets.templates.ghHosts = {
        path = "${config.xdg.configHome}/gh/hosts.yml";
        content = builtins.toJSON {
          "github.com" = {
            user = config.local.site.network.github.owner;
            oauth_token = opnix.placeholder.${secretName "GH_PROJECTS_TOKEN"};
          };
        };
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      local.initialFiles.gh = {
        target = "${config.xdg.configHome}/gh/config.yml";
        inherit (config.xdg.configFile."gh/config.yml") source;
      };
    };
}
