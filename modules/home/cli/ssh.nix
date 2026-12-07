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

      # --- [PEERS] ----------------------------------------------------------------------
      peerBlocks =
        removeAttrs hosts [ host.name ]
        |> lib.mapAttrs (
          name: peer:
          let
            isVm = peer.kind == "nixos-vm";
          in
          {
            header = if isVm then "Host ${name}" else "Host ${name} ${peer.fqdn}";
            User = if peer.user == null || peer.kind == "nixos-vps" then "root" else peer.user;
            SendEnv = "NIX_CONFIG";
          }
          // lib.optionalAttrs isVm {
            HostName = "127.0.0.1";
            Port = peer.vm.sshPort;
            StrictHostKeyChecking = "no";
            UserKnownHostsFile = "/dev/null";
          }
        );
    in
    {
      # --- [PUBLIC_KEY] -----------------------------------------------------------------
      xdg.configFile."ssh/id_ed25519.pub".text = "${user.sshPublicKey}\n";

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
          // lib.optionalAttrs host.isDarwin {
            local-agent = {
              header = ''Match host * exec "test -z $SSH_TTY"'';
              IdentityAgent = ''"${host.sshAgentSocket}"'';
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
