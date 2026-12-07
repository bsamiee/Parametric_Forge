{ config, ... }:
let
  inherit (config.local) tailnet;
in
{
  flake.modules.generic.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
    in
    {
      # --- [ASSERTIONS] -----------------------------------------------------------------
      assertions = [
        {
          assertion = host.isDarwin -> !config.services.tailscale.enable;
          message = "darwin hosts run the Tailscale app, so services.tailscale must stay off";
        }
      ];

      # --- [KNOWN_HOSTS] ----------------------------------------------------------------
      programs.ssh.knownHosts."github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------
      services.openssh = {
        enable = lib.mkDefault (host.kind != "nixos-vps");
        extraConfig = lib.concatStringsSep "\n" (
          [ "AcceptEnv NIX_CONFIG" ]
          ++ lib.optionals host.isDarwin [
            "AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") tailnet.cidrs}"
            "PerSourcePenaltyExemptList ${lib.concatStringsSep "," tailnet.cidrs}"
          ]
        );
      };

      # --- [SUDO] -----------------------------------------------------------------------
      security.sudo.extraConfig = ''
        Defaults always_set_home
        Defaults env_keep += "NIX_CONFIG"
        ${user.username} ALL=(ALL) NOPASSWD: ALL
      '';
    };
}
