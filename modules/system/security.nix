{ siteOptions, ... }:
{
  flake.modules = {

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) user;
        inherit (config.local.site) network;

        # --- [MCX_PAYLOAD]

        # Payload UUIDs derive from their identifiers, so a profile update replaces the installed one
        payload =
          name: settings:
          let
            id = "${network.reverseDns}.${name}";
            hash = lib.toUpper (builtins.hashString "sha256" id);
          in
          settings
          // {
            PayloadIdentifier = id;
            PayloadVersion = 1;
            PayloadUUID =
              [
                [
                  0
                  8
                ]
                [
                  8
                  4
                ]
                [
                  12
                  4
                ]
                [
                  16
                  4
                ]
                [
                  20
                  12
                ]
              ]
              |> map (span: builtins.substring (lib.head span) (lib.last span) hash)
              |> lib.concatStringsSep "-";
          };
        profile =
          name: displayName: content:
          lib.generators.toPlist { escape = true; } (
            payload name {
              PayloadType = "Configuration";
              PayloadDisplayName = displayName;
              PayloadScope = "System";
              PayloadContent = map (row: payload "${name}.${row.name}" row.value) content;
            }
          );
        forced = domain: settings: {
          name = "pref.${domain}";
          value = {
            PayloadType = "com.apple.ManagedClient.preferences";
            PayloadDisplayName = "Forced settings: ${domain}";
            PayloadContent.${domain}.Forced = [ { mcx_preference_settings = settings; } ];
          };
        };
      in
      {
        imports = [ siteOptions ];

        # --- [SUDO]

        # macOS's %admin rule keeps a password on sudo -v, the check xcodes runs before its sudo steps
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

        environment.etc = {
          "mobileconfig/unified-log-private-data.mobileconfig".text =
            profile "logging.private-data" "Unified log private data"
              [
                {
                  name = "system";
                  value = {
                    PayloadType = "com.apple.system.logging";
                    System."Enable-Private-Data" = true;
                  };
                }
              ];

          "mobileconfig/apple-intelligence-off.mobileconfig".text =
            profile "apple-intelligence-off" "Disable Apple Intelligence, Siri & Time Machine"
              [
                # Restrictions bind only supervised Macs, and the Forced MCX payloads bind this one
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

        # --- [DEVELOPER_TOOLS]

        system.activationScripts.postActivation.text = ''
          [[ ''${ /usr/sbin/DevToolsSecurity -status 2>/dev/null; } == *enabled* ]] || /usr/sbin/DevToolsSecurity -enable >/dev/null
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
            execWheelOnly = true;
            extraConfig = ''
              Defaults env_keep += "NIX_CONFIG"
            '';
          };
        };
      };
  };
}
