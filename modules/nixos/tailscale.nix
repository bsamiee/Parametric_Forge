{ config, ... }:
let
  inherit (config.local.network) tailnet;
in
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
        # Read at first boot alone, since tailscaled keeps its node key under /var/lib/tailscale
        authKeyFile = config.local.env.machineSecrets.tailscaleAuthKey;
        extraUpFlags = [ "--advertise-tags=${lib.concatStringsSep "," tailnet.serverTags}" ];
        extraSetFlags = [ "--ssh" ];
      };

      # --- [FIREWALL] -------------------------------------------------------------------

      networking.firewall.trustedInterfaces = lib.optional tailscale.enable tailscale.interfaceName;
    };
}
