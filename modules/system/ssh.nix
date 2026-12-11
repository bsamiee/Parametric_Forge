{
  portOptions,
  siteOptions,
  ...
}:
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, lib, ... }:
      let
        inherit (config.local.site) hosts;
      in
      {
        imports = [ siteOptions ];

        # --- [KNOWN_HOSTS]

        # Root's daemon reads this file too, so remote builds verify peers without accept-new
        programs.ssh.knownHosts = {
          "github.com".publicKey =
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
        }
        // lib.mapAttrs (name: peer: {
          hostNames = [
            name
            peer.fqdn
          ]
          ++ lib.optional (peer.address != null) peer.address;
          publicKey = peer.hostKey;
        }) (lib.filterAttrs (_: peer: peer.hostKey != null) hosts);

        # --- [REMOTE_LOGIN]

        services.openssh = {
          enable = lib.mkDefault true;
          extraConfig = ''
            AcceptEnv NIX_CONFIG
          '';
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) user;
        inherit (config.local.site) network;
      in
      {
        imports = [ siteOptions ];

        # --- [REMOTE_LOGIN]

        services.openssh.extraConfig = ''
          AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") network.tailnet.cidrs}
          PerSourcePenaltyExemptList ${lib.concatStringsSep "," network.tailnet.cidrs}
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { config, lib, ... }:
      {
        imports = [ portOptions ];

        # --- [PORTS]

        local.ports = lib.mkIf config.services.openssh.enable (
          lib.genAttrs (map toString config.services.openssh.ports) (p: "openssh-${p}")
        );
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host secrets user;
        inherit (config.local.site) hosts;

        # --- [PATHS]

        publicKey = "ssh/id_ed25519.pub";
        sshDir = "${config.home.homeDirectory}/.ssh";
        socketDir = "${sshDir}/sockets";
        agentLink = "${sshDir}/agent.sock";
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        local.directories."700" = [
          sshDir
          socketDir
        ];

        # --- [SSH]

        programs.ssh =
          let
            # Peers receive the agent holding the key: the local 1Password socket, else the forwarded one
            agent = lib.mapNullable (socket: ''"${socket}"'') secrets.sshAgentSocket;
          in
          {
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
              local-agent = lib.mkIf (agent != null) {
                header = ''Match host * exec "test -z \"$SSH_CONNECTION\""'';
                IdentityAgent = agent;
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
              # vm-vz alone forwards a host port to guest sshd
              |> lib.filterAttrs (
                _: peer: !peer.isVm || (host.isDarwin && lib.elem "vm-vz" peer.modalities && peer.sshPort != null)
              )
              |> lib.mapAttrs (
                name: peer:
                {
                  User = peer.sshUser;
                  SendEnv = "NIX_CONFIG";
                  ForwardAgent = lib.defaultTo true agent;
                }
                // (
                  if peer.isVm then
                    {
                      HostName = "127.0.0.1";
                      Port = peer.sshPort;
                      StrictHostKeyChecking = "no";
                      UserKnownHostsFile = "/dev/null";
                    }
                  else
                    { header = "Host ${name} ${peer.fqdn}"; }
                )
              )
            );
          };
        # Without a local agent, shells read the forwarded agent through a link each login repoints, which outlives its session
        home.sessionVariables = lib.mkIf (secrets.sshAgentSocket == null) { SSH_AUTH_SOCK = agentLink; };

        # --- [PUBLIC_KEY]

        xdg.configFile.${publicKey}.text = "${user.sshPublicKey}\n";

        # --- [USER_RC]

        # sshd runs ~/.ssh/rc with the session's forwarded SSH_AUTH_SOCK before the login shell starts
        home.file."${sshDir}/rc" = lib.mkIf (secrets.sshAgentSocket == null) {
          text = ''
            if [ -S "$SSH_AUTH_SOCK" ]; then ln -sfn "$SSH_AUTH_SOCK" ${lib.escapeShellArg agentLink}; fi
          '';
        };
      };
  };
}
