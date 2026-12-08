{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) host;
      inherit (config.services) tailscale;
    in
    {

      # --- [TAILSCALE] ------------------------------------------------------------------

      services.tailscale = lib.mkIf host.isVps {
        enable = true;
        openFirewall = true;
        extraSetFlags = [ "--ssh" ];
      };

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------

      # Tailscale SSH serves VPS logins in place of sshd
      services.openssh.enable = lib.mkIf host.isVps false;

      # --- [FIREWALL] -------------------------------------------------------------------

      networking.firewall.trustedInterfaces = lib.optional tailscale.enable tailscale.interfaceName;
    };
}
