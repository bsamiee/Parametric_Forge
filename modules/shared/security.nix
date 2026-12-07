{ config, ... }:
let
  inherit (config.local) org tailnet fleet;
in
{
  flake.modules.generic.core =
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
      assertions = [
        {
          assertion = host.tailscale.mode == "standalone-app" -> !config.services.tailscale.enable;
          message = "standalone-app Tailscale hosts must not enable services.tailscale";
        }
      ];

      # --- [KNOWN_HOSTS]
      programs.ssh.knownHosts = org.knownHosts;

      # --- [REMOTE_LOGIN]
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

      # --- [SUDO]
      security.sudo.extraConfig = ''
        Defaults always_set_home
        Defaults env_keep += "NIX_CONFIG"
        ${lib.optionalString (user != null) "${user.username} ALL=(ALL) NOPASSWD: ALL"}
      '';
    };

  flake.modules.homeManager.core =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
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
      xdg.configFile."ssh/id_ed25519.pub" = lib.mkIf (user != null) {
        text = "${user.sshPublicKey}\n";
      };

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
