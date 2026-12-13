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
          inherit (config.local) user;
          inherit (config.local.site) network;
          hostKeyPath = "/var/lib/ssh/ssh_host_ed25519_key";
          expectedHostKey = config.local.host.hostKey or null;
        in
        {
          imports = [ siteOptions ];

          # --- [HOST_KEY]

          # Host keys stay outside /var/lib/secrets so sshd-keygen never widens secret dir permissions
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

          # --- [SWITCH_CHECKS]

          # Switch aborts when the host key is missing or differs from the declared identity, preventing sshd lockout
          system.preSwitchChecks.sshHostKeyPresent = lib.mkIf config.services.openssh.enable ''
            [[ ! -e /run/booted-system ]] || {
              [[ -s ${hostKeyPath} ]] || {
                printf 'error: %s missing\n' ${hostKeyPath} >&2
                exit 1
              }
              ${lib.optionalString (expectedHostKey != null) ''
                [[ $(${lib.getExe' config.services.openssh.package "ssh-keygen"} -y -P "" -f ${hostKeyPath}) == ${lib.escapeShellArg expectedHostKey}* ]] || {
                  printf 'error: %s does not match the declared SSH host identity\n' ${hostKeyPath} >&2
                  exit 1
                }
              ''}
            }
          '';

          # --- [OPENSSH]

          services.openssh = {
            hostKeys = lib.mkForce [
              {
                path = hostKeyPath;
                type = "ed25519";
              }
            ];
            settings = {
              AllowUsers = [
                "root"
                user.username
              ];
              PerSourcePenaltyExemptList = lib.concatStringsSep "," network.tailnet.cidrs;
            };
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

        # --- [PEERS]

        isLocalVm = peer: lib.hasPrefix "vm-" (toString peer.modality);
        sshPeers =
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (
            _: peer: !isLocalVm peer || (peer.launchHost == host.name && peer.sshPort != null)
          );
        peerBlocks = lib.concatMapAttrs (
          name: peer:
          {
            true.${name} = {
              User = peer.user;
              HostName = "127.0.0.1";
              Port = peer.sshPort;
              SendEnv = "NIX_CONFIG";
              ForwardAgent = true;
              StrictHostKeyChecking = "no";
              UserKnownHostsFile = "/dev/null";
            };
            false = {
              ${name} = {
                header = "Host ${name} ${peer.fqdn}";
                HostName = peer.fqdn;
                User = peer.user;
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
            };
          }
          .${lib.boolToString (isLocalVm peer)}
        ) sshPeers;
        inherit (network.tailnet) magicDnsSuffix;
        tailnetMatch = lib.optional (magicDnsSuffix != null) "Match host *.${magicDnsSuffix}";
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
            // lib.genAttrs tailnetMatch (
              _:
              lib.hm.dag.entryAfter (lib.attrNames peerBlocks) {
                SendEnv = "NIX_CONFIG";
                ForwardAgent = true;
              }
            )
            // {
              "github.com" = {
                User = "git";
                IdentitiesOnly = true;
                IdentityFile = "${config.xdg.configHome}/${publicKey}";
                BatchMode = true;
              };
              # Local sessions share connections, and remote sessions keep their inherited agent
              local-connection = lib.hm.dag.entryAfter (lib.attrNames peerBlocks) (
                {
                  header = ''Match !canonical exec "test -z \"$SSH_CONNECTION\""'';
                  ControlMaster = "auto";
                  ControlPath = "${socketDir}/%C";
                  ControlPersist = "10m";
                }
                // lib.optionalAttrs (secrets.sshAgentSocket != null) {
                  IdentityAgent = ''"${secrets.sshAgentSocket}"'';
                }
              );
              "*" = {
                StrictHostKeyChecking = "accept-new";
                ConnectTimeout = 10;
                ControlPath = "none";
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

        xdg.configFile.${publicKey}.text = "${user.sshPublicKey}\n";
      };
  };
}
