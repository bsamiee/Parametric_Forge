{
  flake.modules.nixos.base =
    { config, lib, ... }:
    {

      # --- [TAILSCALE] ------------------------------------------------------------------

      services.tailscale = lib.mkIf (config.local.host.kind == "nixos-vps") {
        enable = true;
        openFirewall = true;
        extraSetFlags = [ "--ssh" ];
      };
    };
}
