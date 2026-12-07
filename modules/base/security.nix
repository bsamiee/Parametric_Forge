{ config, ... }:
let
  inherit (config.local) tailnet;
in
{
  flake.modules.generic.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
      tailnetInbound = lib.elem host.ssh.inbound [
        "apple-sshd-tailnet"
        "openssh-tailnet"
      ];
      allowedUsers = lib.optional (user != null) user.username ++ lib.optional (!host.isDarwin) "root";
    in
    {
      # --- [ASSERTIONS] -----------------------------------------------------------------
      assertions = [
        {
          assertion = host.tailscale.mode == "standalone-app" -> !config.services.tailscale.enable;
          message = "standalone-app Tailscale hosts must not enable services.tailscale";
        }
      ];

      # --- [KNOWN_HOSTS] ----------------------------------------------------------------
      programs.ssh.knownHosts."github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------
      services.openssh = {
        enable = lib.mkDefault (
          host.ssh.inbound != null
          && host.ssh.inbound != "tailscale-ssh"
          && !(host.tailscale.mode == "daemon" && host.tailscale.sshServer)
        );
        extraConfig = lib.concatStringsSep "\n" (
          [ "AcceptEnv NIX_CONFIG" ]
          ++ lib.optionals (tailnetInbound && allowedUsers != [ ]) [
            "AllowUsers ${
              lib.concatMapStringsSep " " (
                u: lib.concatMapStringsSep " " (cidr: "${u}@${cidr}") tailnet.cidrs
              ) allowedUsers
            }"
            "PerSourcePenaltyExemptList ${lib.concatStringsSep "," tailnet.cidrs}"
          ]
        );
      };

      # --- [SUDO] -----------------------------------------------------------------------
      security.sudo.extraConfig = ''
        Defaults always_set_home
        Defaults env_keep += "NIX_CONFIG"
        ${lib.optionalString (user != null) "${user.username} ALL=(ALL) NOPASSWD: ALL"}
      '';
    };
}
