{

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.onePassword = {
    id = "com.1password.1password";
    path = "/Applications/1Password.app";
    cask = "1password@nightly";
    backgroundArguments = [ "--silent" ];
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [ACTIVATION]

      home.activation.onePasswordSettings = lib.hm.dag.entryAfter [ "writeBoundary" ] (
        lib.hm.generators.mkImpureConfigMerger {
          inherit pkgs;
          format = "json";
          empty = "{}";
          jqOperation = "$dynamic * $static";
          mode = "600";
          path = "${config.home.homeDirectory}/Library/Group Containers/2BUA8C4S2C.com.1password/Library/Application Support/1Password/Data/settings/settings.json";
          staticSettings = (pkgs.formats.json { }).generate "1password-settings.json" {
            "updates.autoUpdate" = false;
          };
        }
      );
    };
}
