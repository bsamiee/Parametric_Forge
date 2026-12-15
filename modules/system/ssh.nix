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
        inherit (lib) mkOption types;
        inherit (config.local) user;
        inherit (config.local.site) network;
        muxCfg = config.local.ssh.remoteBuilds;
        option = type: default: mkOption { inherit type default; };
        muxHosts =
          config.nix.buildMachines
          |> lib.filter (machine: machine.protocol != null)
          |> map (machine: machine.hostName)
          |> lib.unique;
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.ssh.remoteBuilds = {
          controlPath = option types.str "/var/run/ssh-%C";
          controlPersist = option types.str "10m";
          serverAliveInterval = option types.ints.positive 5;
        };

        config = {

          # --- [REMOTE_LOGIN]

          services.openssh.extraConfig = ''
            AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") network.tailnet.cidrs}
            PerSourcePenaltyExemptList ${lib.concatStringsSep "," network.tailnet.cidrs}
          '';

          # --- [KEY_EXCHANGE]

          # Apple's crypto.conf pins ecdh-sha2-nistp256 first in 100-macos.conf, and an earlier drop-in wins for client and server alike
          environment.etc =
            lib.genAttrs [ "ssh/ssh_config.d/090-kex.conf" "ssh/sshd_config.d/090-kex.conf" ]
              (_: {
                text = "KexAlgorithms ^mlkem768x25519-sha256\n";
              });

          # --- [REMOTE_BUILDS]

          # Match the builder name Nix dials before the VM's HostName rewrites it to loopback
          programs.ssh.extraConfig = lib.optionalString (muxHosts != [ ]) ''
            Match localuser root originalhost ${lib.concatStringsSep "," muxHosts}
              ControlMaster auto
              ControlPath ${muxCfg.controlPath}
              ControlPersist ${muxCfg.controlPersist}
              ServerAliveInterval ${toString muxCfg.serverAliveInterval}
          '';
        };
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos = {

      # --- [BASE]

      base =
        { config, lib, ... }:
        {
          imports = [ portOptions ];

          # --- [OPENSSH]

          services.openssh.settings = {
            PasswordAuthentication = false;
            KbdInteractiveAuthentication = false;
          };

          # --- [PORTS]

          local.ports = lib.mkIf config.services.openssh.enable (
            lib.genAttrs (map toString config.services.openssh.ports) (p: "openssh-${p}")
          );

          # --- [OOM]

          # OOMScoreAdjust stays unset so forked SSH shells and remote activations keep score 0
          systemd.services.sshd.serviceConfig = lib.mkIf config.services.openssh.enable {
            MemoryMin = lib.mkDefault "64M";
            ManagedOOMPreference = lib.mkDefault "omit";
          };
        };

      # --- [ROLE_SERVER]

      role-server =
        { config, lib, ... }:
        let
          hostKeyPath = "/var/lib/ssh/ssh_host_ed25519_key";
          expectedHostKey = config.local.host.hostKey or null;
          keygen = lib.getExe' config.services.openssh.package "ssh-keygen";
        in
        {

          # --- [HOST_KEY]

          # Host keys stay outside /var/lib/secrets so sshd-keygen never widens secret dir permissions
          systemd.tmpfiles.settings.ssh."/var/lib/ssh".d = {
            mode = "0755";
            user = "root";
            group = "root";
          };
          # Tailscale SSH reads /etc/ssh host keys, so tailnet and public port 22 present the declared identity
          environment.etc = lib.genAttrs' [ "" ".pub" ] (
            suffix:
            lib.nameValuePair "ssh/ssh_host_ed25519_key${suffix}" {
              source = hostKeyPath + suffix;
              mode = "direct-symlink";
            }
          );

          # --- [SWITCH_CHECKS]

          # Switch aborts when the host key is missing or differs from the declared identity, preventing sshd lockout
          system.preSwitchChecks.sshHostKeyPresent = lib.mkIf config.services.openssh.enable ''
            [[ ! -e /run/booted-system || ( -s ${hostKeyPath}${
              lib.optionalString (
                expectedHostKey != null
              ) " && \${ ${keygen} -y -P \"\" -f ${hostKeyPath}; } == ${lib.escapeShellArg expectedHostKey}*"
            } ) ]] || {
              printf 'error: %s is missing or differs from the declared SSH host identity\n' ${hostKeyPath} >&2
              exit 1
            }
          '';

          # --- [OPENSSH]

          services.openssh.hostKeys = lib.mkForce [
            {
              path = hostKeyPath;
              type = "ed25519";
            }
          ];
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
        inherit (config.local) host user;
        inherit (config.local.site) hosts network;

        # --- [PATHS]

        publicKey = "ssh/id_ed25519.pub";
        sshDir = "${config.home.homeDirectory}/.ssh";
        socketDir = "${sshDir}/sockets";

        # --- [PEERS]

        # Guests with a forwarded port are reachable only from their launch host, others by their own name
        isLocalVm = peer: peer.launchHost != null && peer.sshPort != null;
        isAgentHost = peer: lib.elem "agent-host" peer.roles;
        sshPeers =
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: !isLocalVm peer || peer.launchHost == host.name);
        peerBlocks = lib.concatMapAttrs (
          name: peer:
          {
            true.${name} = {
              User = peer.user;
              HostName = "127.0.0.1";
              Port = peer.sshPort;
              ForwardAgent = !isAgentHost peer;
              StrictHostKeyChecking = "no";
              UserKnownHostsFile = "/dev/null";
            };
            false = {
              ${name} = {
                header = "Host ${name} ${peer.fqdn}";
                HostName = peer.fqdn;
                User = peer.user;
              }
              // lib.optionalAttrs (isAgentHost peer) {
                ForwardAgent = false;
                ServerAliveInterval = 15;
              };
            }
            // lib.optionalAttrs (peer.address != null) {
              "${name}-direct" = {
                header = "Host ${name}-direct ${name}.${network.domain} ${peer.address}";
                HostName = peer.address;
                User = "root";
                ControlPath = "none";
              };
            };
          }
          .${lib.boolToString (isLocalVm peer)}
        ) sshPeers;
        inherit (network.tailnet) magicDnsSuffix;
        tailnetMatch = lib.optional (magicDnsSuffix != null) "Match host *.${magicDnsSuffix}";
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.ssh = {
          agentSessions = lib.mkOption {
            type = lib.types.attrsOf (lib.types.listOf lib.types.str);
            readOnly = true;
            description = "OpenSSH arguments for attaching to each agent host's main Zellij session.";
            default = lib.genAttrs (lib.attrNames (lib.filterAttrs (_: isAgentHost) sshPeers)) (name: [
              "-t"
              name
              "zellij"
              "attach"
              "--create"
              "main"
            ]);
          };
          identityFile = lib.mkOption {
            type = lib.types.str;
            readOnly = true;
            description = "Public key file that selects the user's agent-held key for an SSH client.";
            default = "${config.xdg.configHome}/${publicKey}";
          };
        };

        # --- [DEFINITIONS]

        config.local.directories."700" = [
          sshDir
          socketDir
        ];

        # --- [SSH]

        config.programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          package = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin pkgs.openssh;
          settings =
            peerBlocks
            // lib.genAttrs tailnetMatch (
              _: lib.hm.dag.entryAfter (lib.attrNames peerBlocks) { ForwardAgent = true; }
            )
            // {
              "github.com" = {
                User = "git";
                IdentitiesOnly = true;
                IdentityFile = config.local.ssh.identityFile;
                BatchMode = true;
              };
              # SSH_AUTH_SOCK names the agent, and a block above setting ControlPath none opts out of sharing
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

        # --- [PUBLIC_KEY]

        config.xdg.configFile.${publicKey}.text = "${user.sshPublicKey}\n";
      };
  };
}
