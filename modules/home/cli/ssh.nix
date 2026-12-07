{ config, ... }:
let
  inherit (config.local) fleet;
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

      # --- [PEERS] ----------------------------------------------------------------------
      peers = fleet.sshPeersFor host.name;
      peerBlocks = lib.mapAttrs (
        peerName: peer:
        {
          header =
            if peer.ssh.inbound == "vsock-openssh" then "Host ${peerName}" else "Host ${peerName} ${peer.fqdn}";
          User = peer.ssh.user;
          SendEnv = "NIX_CONFIG";
        }
        // lib.optionalAttrs (peer.ssh.hostName != null) { HostName = peer.ssh.hostName; }
        // lib.optionalAttrs (peer.ssh.port != null) { Port = peer.ssh.port; }
        // lib.optionalAttrs (peer.ssh.inbound == "vsock-openssh") {
          StrictHostKeyChecking = "no";
          UserKnownHostsFile = "/dev/null";
        }
      ) peers;
    in
    {
      # --- [PUBLIC_KEY] -----------------------------------------------------------------
      xdg.configFile."ssh/id_ed25519.pub" = lib.mkIf (user != null) {
        text = "${user.sshPublicKey}\n";
      };

      # --- [CLIENT] ---------------------------------------------------------------------
      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        package = pkgs.openssh;
        settings =
          peerBlocks
          // {
            "github.com" = {
              User = "git";
              IdentitiesOnly = true;
              IdentityFile = "~/.config/ssh/id_ed25519.pub";
              BatchMode = true;
            };
          }
          // lib.optionalAttrs (host.sshAgentSocketRel != null) {
            local-agent = {
              header = ''Match host * exec "test -z $SSH_TTY"'';
              IdentityAgent = ''"${config.home.homeDirectory}/${host.sshAgentSocketRel}"'';
            };
          }
          // {
            "*" = {
              StrictHostKeyChecking = "accept-new";
              ConnectTimeout = 10;
              ControlMaster = "auto";
              ControlPath = "~/.ssh/sockets/%C";
              ControlPersist = "10m";
              ServerAliveInterval = 60;
            };
          };
      };
    };
}
