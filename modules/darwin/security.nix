{ config, ... }:
let
  inherit (config.local) network;
in
{
  flake.modules.darwin.base =
    { config, lib, ... }:
    let
      inherit (config.local) user;
      apps = config.home-manager.users.${user.username}.local.applications;
      aeDir = dirOf apps.afterEffects.path;
    in
    {

      # --- [DEVELOPER_TOOLS] ------------------------------------------------------------

      system.activationScripts.postActivation.text = ''
        [[ ''${ /usr/sbin/DevToolsSecurity -status 2>/dev/null; } == *enabled* ]] || /usr/sbin/DevToolsSecurity -enable >/dev/null
        xcode=/Applications/Xcode.app/Contents/Developer
        [[ ! -d $xcode || ''${ /usr/bin/xcode-select --print-path 2>/dev/null; } == "$xcode" ]] || /usr/bin/xcode-select --switch "$xcode"
        uxp='/Library/Application Support/Adobe/UXP/Developer/settings.json'
        [[ -f $uxp && $(<"$uxp") == '{"developer": true}' ]] || { /bin/mkdir -p "''${uxp%/*}" && printf '%s\n' '{"developer": true}' >"$uxp"; }
        ai=${lib.escapeShellArg "${dirOf apps.illustrator.path}/AIFeatures.cfg"}
        [[ ! -d ''${ai%/*} || -f $ai ]] || printf '%s\n' '<?xml version="1.0" encoding="utf-8"?>' '<Features>' '<Feature name="EnableThirdPartyUXP" enabled="1" configurableInRelease="1"/>' '<Feature name="UXPPluginRuntimeGroupFor3P" enabled="1" configurableInRelease="1"/>' '</Features>' >"$ai"
        ae=${lib.escapeShellArg "/Library/Application Support/Adobe/${baseNameOf aeDir}/developer-mode"}
        [[ ! -d ${lib.escapeShellArg aeDir} || -f $ae ]] || { /bin/mkdir -p "''${ae%/*}" && : >"$ae"; }
      '';

      # --- [UNIFIED_LOG_PRIVATE_DATA] ---------------------------------------------------

      environment.etc."mobileconfig/unified-log-private-data.mobileconfig".text =
        lib.generators.toPlist { escape = true; }
          {
            PayloadType = "Configuration";
            PayloadVersion = 1;
            PayloadIdentifier = "${network.reverseDns}.logging.private-data";
            PayloadUUID = "6F0D3C1E-5B7A-4E2C-9A41-3D8E2F7B9C10";
            PayloadDisplayName = "Unified log private data";
            PayloadScope = "System";
            PayloadContent = [
              {
                PayloadType = "com.apple.system.logging";
                PayloadVersion = 1;
                PayloadIdentifier = "${network.reverseDns}.logging.private-data.system";
                PayloadUUID = "A2B4C6D8-1E3F-4A5B-8C7D-9E0F1A2B3C4D";
                System."Enable-Private-Data" = true;
              }
            ];
          };

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------

      services.openssh.extraConfig = ''
        AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") network.tailnet.cidrs}
        PerSourcePenaltyExemptList ${lib.concatStringsSep "," network.tailnet.cidrs}
      '';

      # --- [SUDO] -----------------------------------------------------------------------

      security.sudo.extraConfig = ''
        Defaults always_set_home
        ${user.username} ALL=(ALL) NOPASSWD: ALL
      '';

      # --- [FIREWALL] -------------------------------------------------------------------

      networking.applicationFirewall.enable = false;

      # --- [GATEKEEPER] -----------------------------------------------------------------

      system.defaults.CustomSystemPreferences."/Library/Preferences/com.apple.security".GKAutoRearm =
        false;

      # --- [PAM] ------------------------------------------------------------------------

      security.pam.services.sudo_local.enable = false;
    };
}
