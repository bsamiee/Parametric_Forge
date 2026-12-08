{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      tailscale = config.services.tailscale;
    in
    {

      # --- [FIREWALL] -------------------------------------------------------------------

      networking = {
        nftables.enable = true;
        firewall.trustedInterfaces = lib.optional tailscale.enable tailscale.interfaceName;
      };

      # --- [SUDO] -----------------------------------------------------------------------

      security.sudo.wheelNeedsPassword = false;
    };
}
