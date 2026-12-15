{
  lib,
  portOptions,
  siteOptions,
  ...
}:
let

  # --- [KEYS] ---------------------------------------------------------------------------

  # Root's daemon reads this file too, so remote builds verify peers without accept-new
  sshKnownHosts =
    { hosts, network, ... }:
    {
      "github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
    }
    // (
      lib.filterAttrs (_: peer: peer.keys.host != null) hosts
      |> lib.mapAttrs (
        name: peer: {
          hostNames = [
            name
            peer.fqdn
          ]
          ++ lib.optional (peer.address != null) "${name}.${network.domain}"
          ++ peer.addresses;
          publicKey = peer.keys.host;
        }
      )
    );
  renderKnownHosts = lib.concatMapAttrsStringSep "" (
    name: entry: "${lib.concatStringsSep "," (entry.hostNames or [ name ])} ${entry.publicKey}\n"
  );
  # Every host's user key beside the agent-held key, so each host reaches every other
  sshAuthorizedKeys =
    { user, site, ... }:
    lib.unique ([ user.signingKey ] ++ lib.mapAttrsToList (_: peer: peer.keys.user) site.hosts);

  # --- [CLIENT_BLOCKS] ------------------------------------------------------------------

  sshValue = value: { bool = lib.boolToYesNo value; }.${builtins.typeOf value} or (toString value);
  # Blocks keep their list order, since ssh_config applies the first value it reads for each keyword
  renderSshConfig = lib.concatMapStringsSep "\n" (
    block:
    "Host ${block.pattern}\n"
    + lib.concatMapAttrsStringSep "" (key: value: "  ${key} ${sshValue value}\n") block.settings
  );
  # Guests with a forwarded port answer only on their launch host's loopback, other peers by tailnet name and uplink
  sshClientBlocks =
    { hosts, network, ... }:
    source:
    let
      onLoopback = peer: peer.sshPort != null && peer.launchHost == source.name;
      agentHost = peer: lib.elem "agent-host" peer.roles;
      routes =
        peer:
        {
          true = [
            {
              pattern = peer.name;
              settings = {
                HostName = "127.0.0.1";
                Port = peer.sshPort;
                User = peer.user;
                ForwardAgent = !agentHost peer;
                StrictHostKeyChecking = "no";
                UserKnownHostsFile = "/dev/null";
              };
            }
          ];
          false = [
            {
              pattern = "${peer.name} ${peer.fqdn}";
              settings = {
                HostName = peer.fqdn;
                User = peer.user;
                ForwardAgent = !agentHost peer;
              }
              // lib.optionalAttrs (agentHost peer) { ServerAliveInterval = 15; };
            }
          ]
          ++ lib.optional (peer.address != null) {
            pattern = "${peer.name}-direct ${peer.name}.${network.domain} ${peer.address}";
            settings = {
              HostName = peer.address;
              User = "root";
              ControlPath = "none";
            };
          };
        }
        .${lib.boolToString (onLoopback peer)};
    in
    (
      removeAttrs hosts [ source.name ]
      |> lib.filterAttrs (_: peer: peer.sshPort == null || onLoopback peer)
      |> lib.attrValues
      |> lib.concatMap routes
    )
    ++ [
      {
        pattern = "*";
        # Per-user socket path under /tmp needs no directory on any account, root included
        settings = {
          ControlMaster = "auto";
          ControlPath = "/tmp/ssh-%i-%C";
          ControlPersist = "10m";
          ServerAliveInterval = 60;
        };
      }
    ];
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = {
    inherit
      renderKnownHosts
      renderSshConfig
      sshAuthorizedKeys
      sshClientBlocks
      sshKnownHosts
      ;
  };

  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, lib, ... }:
      let
        inherit (lib) mkOption types;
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

          # --- [KNOWN_HOSTS]

          programs.ssh.knownHosts = sshKnownHosts config.local.site;

          # --- [REMOTE_BUILDS]

          # Root's daemon shares one master per builder, matched on the name Nix dials before a HostName rewrite
          programs.ssh.extraConfig = lib.mkBefore (
            lib.optionalString (muxHosts != [ ]) ''
              Match localuser root originalhost ${lib.concatStringsSep "," muxHosts}
                ControlMaster auto
                ControlPath ${muxCfg.controlPath}
                ControlPersist ${muxCfg.controlPersist}
                ServerAliveInterval ${toString muxCfg.serverAliveInterval}
            ''
          );

          # --- [REMOTE_LOGIN]

          services.openssh.enable = lib.mkDefault true;
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) user;
        inherit (config.local.site.network.tailnet) cidrs;
      in
      {

        # --- [CLIENT]

        programs.ssh.extraConfig = renderSshConfig (sshClientBlocks config.local.site config.local.host);

        # --- [REMOTE_LOGIN]

        services.openssh.extraConfig = ''
          AllowUsers ${lib.concatMapStringsSep " " (cidr: "${user.username}@${cidr}") cidrs}
          PerSourcePenaltyExemptList ${lib.concatStringsSep "," cidrs}
        '';

        # --- [KEY_EXCHANGE]

        # Apple's crypto.conf pins ecdh-sha2-nistp256 first in 100-macos.conf, and an earlier drop-in wins for client and server alike
        environment.etc =
          lib.genAttrs [ "ssh/ssh_config.d/090-kex.conf" "ssh/sshd_config.d/090-kex.conf" ]
            (_: {
              text = "KexAlgorithms ^mlkem768x25519-sha256\n";
            });
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos = {

      # --- [BASE]

      base =
        { config, lib, ... }:
        {
          imports = [ portOptions ];

          # --- [CLIENT]

          programs.ssh.hosts =
            sshClientBlocks config.local.site config.local.host
            |> lib.imap1 (
              index: block: lib.nameValuePair block.pattern (block.settings // { order = 100 * index; })
            )
            |> lib.listToAttrs;

          # --- [OPENSSH]

          # Declared keys alone log in, so a key removed from identities.json stops working on the next switch
          services.openssh = {
            authorizedKeysInHomedir = false;
            settings = {
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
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
          hostKeyPath = "/var/lib/ssh/ssh_host_ed25519_key";
          expectedHostKey = config.local.host.keys.host;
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
        inherit (config.local.site) hosts;
        inherit (config.local.site.network.tailnet) magicDnsSuffix;
        publicKey = "ssh/id_ed25519.pub";
        sshDir = "${config.home.homeDirectory}/.ssh";
        # Agent hosts this host dials by name, forwarded guests only from their launch host
        agentPeers =
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (
            _: peer: lib.elem "agent-host" peer.roles && (peer.sshPort == null || peer.launchHost == host.name)
          );
      in
      {
        imports = [ siteOptions ];

        # --- [OPTIONS]

        options.local.ssh = {
          agentSessions = lib.mkOption {
            type = lib.types.attrsOf (lib.types.listOf lib.types.str);
            readOnly = true;
            description = "OpenSSH arguments for attaching to each agent host's main Zellij session.";
            default = lib.genAttrs (lib.attrNames agentPeers) (name: [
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

        config.local.directories."700" = [ sshDir ];

        # --- [SSH]

        # Peer blocks and connection sharing live in the system client file every account reads
        config.programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          package = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin pkgs.openssh;
          settings = {
            "github.com" = {
              User = "git";
              IdentitiesOnly = true;
              IdentityFile = config.local.ssh.identityFile;
              BatchMode = true;
            };
            "*" = {
              StrictHostKeyChecking = "accept-new";
              ConnectTimeout = 10;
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
