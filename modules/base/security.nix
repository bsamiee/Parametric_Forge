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
      # --- [KNOWN_HOSTS] ----------------------------------------------------------------
      programs.ssh.knownHosts."github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";

      # --- [REMOTE_LOGIN] ---------------------------------------------------------------
      services.openssh = lib.mkIf (host.kind != "nixos-vps") {
        enable = true;
        extraConfig = ''
          AcceptEnv NIX_CONFIG
        ''
        + lib.optionalString host.isDarwin ''
          AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") tailnet.cidrs}
          PerSourcePenaltyExemptList ${lib.concatStringsSep "," tailnet.cidrs}
        '';
      };

      # --- [SUDO] -----------------------------------------------------------------------
      security.sudo.extraConfig = ''
        Defaults env_keep += "NIX_CONFIG"
      ''
      + lib.optionalString host.isDarwin ''
        Defaults always_set_home
        ${user.username} ALL=(ALL) NOPASSWD: ALL
      '';
    };
}
