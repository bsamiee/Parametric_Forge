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
        inherit (config.local.site) hosts network;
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
          ++ lib.optional (peer.address != null) "${name}.${network.domain}"
          ++ peer.addresses;
          publicKey = peer.hostKey;
        }) (lib.filterAttrs (_: peer: peer.hostKey != null) hosts);

        # --- [REMOTE_LOGIN]

        services.openssh.enable = lib.mkDefault true;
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
          AcceptEnv NIX_CONFIG
          AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") network.tailnet.cidrs}
          PerSourcePenaltyExemptList ${lib.concatStringsSep "," network.tailnet.cidrs}
        '';
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos = {

      # --- [BASE]

      base =
        { config, lib, ... }:
        {
          imports = [ portOptions ];

          # --- [OPENSSH]

          services.openssh = {
            authorizedKeysInHomedir = false;
            settings = {
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
              StreamLocalBindUnlink = true;
              AcceptEnv = [
                "NIX_CONFIG"
                "NIXOS_NO_CHECK"
              ];
            };
          };

          # --- [PORTS]

          local.ports = lib.mkIf config.services.openssh.enable (
            lib.genAttrs (map toString config.services.openssh.ports) (p: "openssh-${p}")
          );

          # --- [OOM]

          # Omit OOMScoreAdjust so forked SSH shells and activate-rs stay at score 0
          systemd.services.sshd.serviceConfig = {
            MemoryMin = lib.mkDefault "64M";
            ManagedOOMPreference = lib.mkDefault "omit";
          };
        };

      # --- [ROLE_SERVER]

      role-server =
        { config, lib, ... }:
        let
          inherit (config.local) user;
          inherit (config.local.site) network;
          hostKeyPath = "/var/lib/ssh/ssh_host_ed25519_key";
        in
        {
          imports = [ siteOptions ];

          # --- [HOST_KEY]

          # Isolate host keys outside /var/lib/secrets so sshd-keygen never widens secret dir permissions
          systemd.tmpfiles.settings.ssh."/var/lib/ssh".d = {
            mode = "0755";
            user = "root";
            group = "root";
          };
          environment.etc = {
            "ssh/ssh_host_ed25519_key" = {
              source = hostKeyPath;
              mode = "direct-symlink";
            };
            "ssh/ssh_host_ed25519_key.pub" = {
              source = "${hostKeyPath}.pub";
              mode = "direct-symlink";
            };
          };

          # --- [OPENSSH]

          services.openssh = {
            hostKeys = lib.mkForce [
              {
                path = hostKeyPath;
                type = "ed25519";
              }
            ];
            settings.AllowUsers = [
              "root"
              user.username
            ];
            # sshd.nix omits PerSourcePenaltyExemptList from commaSeparated; exempt tailnet from default penalties
            extraConfig = ''
              PerSourcePenaltyExemptList ${lib.concatStringsSep "," network.tailnet.cidrs}
            '';
          };
        };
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
        inherit (config.local.site) hosts network;

        # --- [PATHS]

        publicKey = "ssh/id_ed25519.pub";
        sshDir = "${config.home.homeDirectory}/.ssh";
        socketDir = "${sshDir}/sockets";
        agentLink = "${sshDir}/agent.sock";

        # --- [PEERS]

        # Peers receive the agent holding the key: the local 1Password socket, else the forwarded one
        agent = lib.mapNullable (socket: ''"${socket}"'') secrets.sshAgentSocket;
        isLocalVm = peer: !peer.deploy && lib.any (lib.hasPrefix "vm-") peer.modalities;
        sshPeers =
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (
            _: peer: !isLocalVm peer || ((peer.launchHost or null) == host.name && peer.sshPort != null)
          );
        peerBlocks = lib.concatMapAttrs (
          name: peer:
          if isLocalVm peer then
            {
              ${name} = {
                User = peer.sshUser;
                HostName = "127.0.0.1";
                Port = peer.sshPort;
                SendEnv = "NIX_CONFIG";
                ForwardAgent = lib.defaultTo true agent;
                StrictHostKeyChecking = "no";
                UserKnownHostsFile = "/dev/null";
              };
            }
          else
            {
              ${name} = {
                header = "Host ${name} ${peer.fqdn}";
                User = peer.sshUser;
              };
            }
            // lib.optionalAttrs (peer.address != null) {
              "${name}-direct" = {
                header = "Host ${name}-direct ${name}.${network.domain} ${peer.address}";
                HostName = peer.address;
                User = "root";
                ControlMaster = "no";
                ControlPath = "none";
                SendEnv = "NIX_CONFIG";
              };
            }
        ) sshPeers;
        inherit (network.tailnet) magicDnsSuffix;
        tailnetCanonical = lib.optional (magicDnsSuffix != null) "Match canonical host *.${magicDnsSuffix}";
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        local.directories."700" = [
          sshDir
          socketDir
        ];

        # --- [SSH]

        programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          package = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin pkgs.openssh;
          settings =
            peerBlocks
            // lib.genAttrs tailnetCanonical (
              _:
              lib.hm.dag.entryAfter (lib.attrNames peerBlocks) {
                SendEnv = "NIX_CONFIG";
                ForwardAgent = lib.defaultTo true agent;
              }
            )
            // {
              "github.com" = {
                User = "git";
                IdentitiesOnly = true;
                IdentityFile = "${config.xdg.configHome}/${publicKey}";
                BatchMode = true;
              };
              local-agent = lib.mkIf (agent != null) (
                lib.hm.dag.entryAfter tailnetCanonical {
                  header = ''Match host * exec "test -z \"$SSH_CONNECTION\""'';
                  IdentityAgent = agent;
                }
              );
              "*" = {
                StrictHostKeyChecking = "accept-new";
                ConnectTimeout = 10;
                ControlMaster = "auto";
                ControlPath = "${socketDir}/%C";
                ControlPersist = "10m";
                ServerAliveInterval = 60;
              }
              // lib.optionalAttrs (magicDnsSuffix != null) {
                CanonicalizeHostname = true;
                CanonicalizeMaxDots = 0;
                CanonicalDomains = [ magicDnsSuffix ];
              };
            };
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
