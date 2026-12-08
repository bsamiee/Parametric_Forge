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
      inherit (config.local) host secrets user;

      # --- [PATHS] ----------------------------------------------------------------------

      publicKey = "ssh/id_ed25519.pub";
      sshDir = "${config.home.homeDirectory}/.ssh";
      socketDir = "${sshDir}/sockets";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.directories."700" = [
        sshDir
        socketDir
      ];

      # --- [SSH] ------------------------------------------------------------------------

      programs.ssh = {
        enable = true;
        enableDefaultConfig = false;
        package = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin pkgs.openssh;
        settings = {
          "github.com" = {
            User = "git";
            IdentitiesOnly = true;
            IdentityFile = "${config.xdg.configHome}/${publicKey}";
            BatchMode = true;
          };
          local-agent = lib.mkIf (secrets.sshAgentSocket != null) {
            header = ''Match host * exec "test -z \"$SSH_CONNECTION\""'';
            IdentityAgent = ''"${secrets.sshAgentSocket}"'';
          };
          "*" = {
            StrictHostKeyChecking = "accept-new";
            ConnectTimeout = 10;
            ControlMaster = "auto";
            ControlPath = "${socketDir}/%C";
            ControlPersist = "10m";
            ServerAliveInterval = 60;
          };
        }
        // (
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: !peer.isVm || (host.isDarwin && peer.vm.sshPort != null))
          |> lib.mapAttrs (
            name: peer:
            {
              User = peer.sshUser;
              SendEnv = "NIX_CONFIG";
            }
            // (
              if peer.isVm then
                {
                  HostName = "127.0.0.1";
                  Port = peer.vm.sshPort;
                  StrictHostKeyChecking = "no";
                  UserKnownHostsFile = "/dev/null";
                }
              else
                { header = "Host ${name} ${peer.fqdn}"; }
            )
          )
        );
      };

      # --- [PUBLIC_KEY] -----------------------------------------------------------------

      xdg.configFile.${publicKey}.text = "${user.sshPublicKey}\n";
    };
}
