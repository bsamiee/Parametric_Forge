{
  flake.modules.homeManager.darwin =
    { config, lib, ... }:
    {

      # --- [DEVTOOLS] -------------------------------------------------------------------

      # Discord rewrites settings.json with its window state, so the key is merged into its file
      home.activation.enableDiscordDevTools =
        let
          key = "DANGEROUS_ENABLE_DEVTOOLS_ONLY_ENABLE_IF_YOU_KNOW_WHAT_YOURE_DOING";
        in
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          (
            settings=${lib.escapeShellArg "${config.home.homeDirectory}/Library/Application Support/discord/settings.json"}
            jq -e '.${key} == true' "$settings" &>/dev/null && exit 0
            current='{}'
            if [[ -s $settings ]]; then
              current=$(<"$settings")
            fi
            merged=''${ jq '.${key} = true' <<<"$current"; }
            if [[ -v DRY_RUN ]]; then
              echo "update $settings"
            else
              mkdir -p "''${settings%/*}"
              printf '%s\n' "$merged" >"$settings.tmp"
              mv -f "$settings.tmp" "$settings"
            fi
          )
        '';
    };
}
