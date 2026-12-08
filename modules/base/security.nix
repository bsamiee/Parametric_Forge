{ config, ... }:
let
  inherit (config.local) hosts;
in
{
  flake.modules.generic.base =
    { lib, ... }:
    {

      # --- [KNOWN_HOSTS] ----------------------------------------------------------------

      # Root's daemon reads this file too, so remote builds verify peers without accept-new
      programs.ssh.knownHosts = {
        "github.com".publicKey =
          "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
      }
      // lib.mapAttrs (name: peer: {
        hostNames = [
          name
          peer.fqdn
        ]
        ++ lib.optional (peer.address != null) peer.address;
        publicKey = peer.hostKey;
      }) (lib.filterAttrs (_: peer: peer.hostKey != null) hosts);

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------

      services.openssh = {
        enable = lib.mkDefault true;
        extraConfig = ''
          AcceptEnv NIX_CONFIG
        '';
      };

      # --- [SUDO] -----------------------------------------------------------------------

      security.sudo.extraConfig = ''
        Defaults env_keep += "NIX_CONFIG"
      '';
    };
}
