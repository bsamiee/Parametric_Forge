{
  flake.modules.nixos.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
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

      # Autoconnect waits for the key to be provisioned; a non-ephemeral node never needs it again after joining.
      systemd.services.tailscaled-autoconnect = lib.mkIf (cfg.enable && cfg.authKeyFile != null) {
        unitConfig.ConditionPathExists = cfg.authKeyFile;
        serviceConfig.ExecStartPost = lib.mkIf (
          cfg.authKeyParameters.ephemeral != true
        ) "+${lib.getExe' pkgs.coreutils "rm"} -f ${lib.escapeShellArg cfg.authKeyFile}";
      };
    };
}
