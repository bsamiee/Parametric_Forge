{ siteOptions, ... }:
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base = {

      # --- [SUDO]

      security.sudo.extraConfig = ''
        Defaults env_keep += "NIX_CONFIG"
      '';
    };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) user;
        inherit (config.local.site) network;
      in
      {
        imports = [ siteOptions ];

        # --- [SUDO]

        # macOS's %admin rule keeps a password on sudo -v, the check xcodes runs before its sudo steps
        security.sudo.extraConfig = ''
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

        # --- [UNIFIED_LOG_PRIVATE_DATA]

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

        # --- [DEVELOPER_TOOLS]

        system.activationScripts.postActivation.text = ''
          [[ ''${ /usr/sbin/DevToolsSecurity -status 2>/dev/null; } == *enabled* ]] || /usr/sbin/DevToolsSecurity -enable >/dev/null
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { config, ... }:
      {

        # --- [FIREWALL]

        networking.nftables.enable = true;

        # --- [SUDO]

        security.sudo.wheelNeedsPassword = false;

        # --- [SECRETS]

        systemd.tmpfiles.settings.secrets.${config.local.env.machineSecrets.dir}.d = {
          mode = "0750";
          user = "root";
          group = "wheel";
        };
      };
  };
}
