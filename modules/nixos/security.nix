{
  flake.modules.nixos.base = {

    # --- [FIREWALL] ---------------------------------------------------------------------

    networking.nftables.enable = true;

    # --- [SUDO] -------------------------------------------------------------------------

    security.sudo.wheelNeedsPassword = false;
  };
}
