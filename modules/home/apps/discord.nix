{
  flake.modules.homeManager.darwin =
    { config, mergeAppJson, ... }:
    {

      # --- [DEVTOOLS] -------------------------------------------------------------------

      home.activation.enableDiscordDevTools = mergeAppJson {
        file = "${config.home.homeDirectory}/Library/Application Support/discord/settings.json";
        exe = "Discord";
        patch.DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING = true;
      };
    };
}
