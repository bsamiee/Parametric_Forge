{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      cfg = config.services.tailscale;
    in
    {

      # --- [FIREWALL] -------------------------------------------------------------------

      networking = {
        nftables.enable = true;
        firewall.trustedInterfaces = lib.optional cfg.enable cfg.interfaceName;
      };

      # --- [TAILSCALE] ------------------------------------------------------------------

      services.tailscale = lib.mkIf (config.local.host.kind == "nixos-vps") {
        enable = true;
        openFirewall = true;
        extraSetFlags = [ "--ssh" ];
      };
    };
}
