{
  flake.modules.nixos.base =
    { config, ... }:
    {

      # --- [FIREWALL] ---------------------------------------------------------------------

      networking.nftables.enable = true;

      # --- [SUDO] -------------------------------------------------------------------------

      security.sudo.wheelNeedsPassword = false;

      # --- [SECRETS] ----------------------------------------------------------------------

      systemd.tmpfiles.settings.secrets.${config.local.env.machineSecrets.dir}.d = {
        mode = "0750";
        user = "root";
        group = "wheel";
      };
    };
}
