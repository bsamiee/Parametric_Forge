{ config, ... }:
let
  inherit (config.local) hosts;
in
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;

      # --- [PATHS] ----------------------------------------------------------------------

      publicKey = "ssh/id_ed25519.pub";
    in
    {

      # --- [SSH] ------------------------------------------------------------------------

      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        package = lib.mkIf host.isDarwin pkgs.openssh;
        settings = {
          "github.com" = {
            User = "git";
            IdentitiesOnly = true;
            IdentityFile = "${config.xdg.configHome}/${publicKey}";
            BatchMode = true;
          };
          local-agent = lib.mkIf (host.sshAgentSocket != null) {
            header = ''Match host * exec "test -z $SSH_TTY"'';
            IdentityAgent = ''"${host.sshAgentSocket}"'';
          };
          "*" = {
            StrictHostKeyChecking = "accept-new";
            ConnectTimeout = 10;
            ControlMaster = "auto";
            ControlPath = "~/.ssh/sockets/%C";
            ControlPersist = "10m";
            ServerAliveInterval = 60;
          };
        }
        // lib.mapAttrs (
          name: peer:
          {
            User = if peer.user == null || peer.kind == "nixos-vps" then "root" else peer.user;
            SendEnv = "NIX_CONFIG";
          }
          // (
            if peer.kind == "nixos-vm" then
              {
                HostName = "127.0.0.1";
                Port = peer.vm.sshPort;
                StrictHostKeyChecking = "no";
                UserKnownHostsFile = "/dev/null";
              }
            else
              { header = "Host ${name} ${peer.fqdn}"; }
          )
        ) (removeAttrs hosts [ host.name ]);
      };

      # --- [PUBLIC_KEY] -----------------------------------------------------------------

      xdg.configFile.${publicKey}.text = "${user.sshPublicKey}\n";
    };
}
