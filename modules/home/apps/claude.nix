{
  flake.modules.homeManager.darwin = {

    # --- [CATALOG] ----------------------------------------------------------------------

    local.applications.claude = {
      id = "com.anthropic.claudefordesktop";
      path = "/Applications/Claude.app";
    };

    # --- [DEVTOOLS] ---------------------------------------------------------------------

    home.file."Library/Application Support/Claude/developer_settings.json" = {
      text = builtins.toJSON { allowDevTools = true; };
      force = true;
    };
  };
}
