{ siteOptions, ... }:
{
  flake.modules = {

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) user;
        inherit (config.local.site) network;

        # --- [MCX_PAYLOAD]

        payload =
          name: settings:
          let
            body = settings // {
              PayloadIdentifier = "${network.reverseDns}.${name}";
              PayloadVersion = 1;
            };
          in
          body
          // {
            PayloadUUID =
              builtins.toJSON body
              |> builtins.hashString "sha256"
              |> lib.toUpper
              |> builtins.match "(.{8})(.{4})(.{4})(.{4})(.{12}).*"
              |> lib.concatStringsSep "-";
          };
        profile =
          name: displayName: content:
          payload name {
            PayloadType = "Configuration";
            PayloadDisplayName = displayName;
            PayloadScope = "System";
            PayloadContent = map (row: payload "${name}.${row.name}" row.value) content;
          };
        forced = domain: settings: {
          name = "pref.${domain}";
          value = {
            PayloadType = "com.apple.ManagedClient.preferences";
            PayloadDisplayName = "Forced settings: ${domain}";
            PayloadContent.${domain}.Forced = [ { mcx_preference_settings = settings; } ];
          };
        };

        # --- [PROFILES]

        profiles = {
          onepassword-updates = profile "onepassword-updates" "1Password updates through Homebrew" [
            (forced "com.1password.1password" { "updates.autoUpdate" = false; })
          ];

          unified-log-private-data = profile "logging.private-data" "Unified log private data" [
            {
              name = "system";
              value = {
                PayloadType = "com.apple.system.logging";
                System."Enable-Private-Data" = true;
              };
            }
          ];

          apple-intelligence-off =
            profile "apple-intelligence-off" "Disable Apple Intelligence, Siri & Time Machine"
              [
                {
                  name = "restrictions";
                  value = {
                    PayloadType = "com.apple.applicationaccess";
                    PayloadDisplayName = "Apple Intelligence & Siri Restrictions";
                    allowAssistant = false;
                    allowWritingTools = false;
                    allowGenmoji = false;
                    allowImagePlayground = false;
                    allowExternalIntelligenceIntegrations = false;
                    allowExternalIntelligenceIntegrationsSignIn = false;
                    allowMailSummary = false;
                    allowMailSmartReplies = false;
                    allowSafariSummary = false;
                    allowNotesTranscriptionSummary = false;
                    allowNotesTranscription = false;
                    allowAppleIntelligenceReport = false;
                    allowSiriServerLogging = false;
                    allowSpotlightInternetResults = false;
                    allowDiagnosticSubmission = false;
                    allowApplePersonalizedAdvertising = false;
                  };
                }
                (forced "com.apple.TimeMachine" {
                  AutoBackup = false;
                  DoNotOfferNewDisksForBackup = true;
                })
                (forced "com.apple.assistant.support" {
                  "Assistant Enabled" = false;
                  "Siri Data Sharing Opt-In Status" = 2;
                  "Search Queries Data Sharing Status" = 2;
                })
                (forced "com.apple.Siri" {
                  StatusMenuVisible = false;
                  VoiceTriggerUserEnabled = false;
                })
                (forced "group.com.apple.mail" {
                  DisableAutomaticMessageSummarization = true;
                  PersonalizedSmartReplies = false;
                })
                (forced "group.com.apple.usernoted" { summarize_previews = false; })
                (forced "com.apple.MobileSMS" { messageSummarizationEnabled = false; })
                (forced "com.apple.spatialphotosrelive" { LocallyDisabled = true; })
                (forced ".GlobalPreferences" { NSAutomaticInlinePredictionEnabled = false; })
              ];
        };
      in
      {
        imports = [ siteOptions ];

        # --- [SUDO]

        security.sudo.extraConfig = ''
          Defaults env_keep += "NIX_CONFIG"
          Defaults always_set_home
          Defaults verifypw=any
          ${user.username} ALL=(ALL) NOPASSWD: ALL
        '';
        security.pam.services.sudo_local.enable = false;

        # --- [FIREWALL]

        networking.applicationFirewall.enable = false;

        # --- [GATEKEEPER]

        system.defaults.CustomSystemPreferences."/Library/Preferences/com.apple.security".GKAutoRearm =
          false;

        # --- [CONFIG_FILES]

        environment.etc = lib.mapAttrs' (
          name: body:
          lib.nameValuePair "mobileconfig/${name}.mobileconfig" {
            text = lib.generators.toPlist { escape = true; } body;
          }
        ) profiles;

        # --- [ACTIVATION]

        system.activationScripts.postActivation.text = ''
          [[ ''${ /usr/sbin/DevToolsSecurity -status 2>/dev/null; } == *enabled* ]] || /usr/sbin/DevToolsSecurity -enable >/dev/null
          _pending_sh=''${ /usr/bin/profiles show -type configuration -output stdout-xml |
            /usr/bin/plutil -convert json -o - - |
            ${lib.getExe pkgs.jq} -nr --argjson want ${
              lib.escapeShellArg (
                builtins.toJSON (
                  lib.mapAttrs' (
                    name: body:
                    lib.nameValuePair body.PayloadUUID "/etc/${
                      config.environment.etc."mobileconfig/${name}.mobileconfig".target
                    }"
                  ) profiles
                )
              )
            } '$want | del(.[inputs[][].ProfileUUID]) | .[] | @sh'; }
          declare -a _pending="($_pending_sh)"
          _console_uid=''${ /usr/bin/stat -f %u /dev/console; }
          (( ! ''${#_pending[@]} || _console_uid != ''${ /usr/bin/id -u ${lib.escapeShellArg user.username}; } )) ||
            /bin/launchctl asuser "$_console_uid" /usr/bin/sudo -u ${lib.escapeShellArg user.username} \
              /usr/bin/open "''${_pending[@]}" x-apple.systempreferences:com.apple.Profiles-Settings.extension
          unset _pending _pending_sh _console_uid
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { lib, ... }:
      {

        # --- [FIREWALL]

        networking.nftables.enable = lib.mkDefault true;

        # --- [SUDO]

        security = {
          sudo.enable = lib.mkDefault false;
          sudo-rs = {
            enable = lib.mkDefault true;
            wheelNeedsPassword = false;
            extraConfig = ''
              Defaults env_keep += "NIX_CONFIG"
            '';
          };
        };
      };
  };
}
