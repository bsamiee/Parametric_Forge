{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local.host) uplink;
    in
    {

      # --- [NETWORKD] -------------------------------------------------------------------

      networking = {
        useNetworkd = true;
        useDHCP = lib.mkIf (uplink != null) false;
      };
      systemd.network = {
        # networkd otherwise deletes the policy rules and table 52 routes tailscaled installs
        config.networkConfig = {
          ManageForeignRoutingPolicyRules = false;
          ManageForeignRoutes = false;
        };
        networks."10-uplink" = lib.mkIf (uplink != null) {
          matchConfig.MACAddress = uplink.mac;
          address = uplink.addresses;
          routes = map (gateway: {
            Gateway = gateway;
            GatewayOnLink = true;
          }) uplink.gateways;
          networkConfig.IPv6AcceptRA = false;
          linkConfig.RequiredForOnline = "routable";
        };
      };
    };
}
