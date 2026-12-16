{
  lib,
  mkDerived,
  portOptions,
  self,
  siteOptions,
  ...
}:
let

  # --- [LINUX_BUILDER] ------------------------------------------------------------------

  builders =
    hosts:
    lib.filterAttrs (_: host: lib.elem "linux-builder" host.aspects) hosts
    |> lib.mapAttrs (
      name: _: self.darwinConfigurations.${name}.config.nix.linux-builder.package.nixosConfig
    );

  # --- [KEYS] ---------------------------------------------------------------------------

  # Root's daemon reads this file too, so remote builds verify peers without accept-new
  sshKnownHosts =
    { hosts, network, ... }:
    {
      "github.com".publicKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl";
    }
    // lib.mapAttrs' (
      name: guest:
      lib.nameValuePair "${name}-builder" {
        # nix-darwin sets HostKeyAlias for the local builder.
        hostNames = [
          "linux-builder"
          "${name}-builder"
        ];
        publicKey = lib.removeSuffix "\n" (
          builtins.readFile guest.environment.etc."ssh/ssh_host_ed25519_key.pub".source
        );
      }
    ) (builders hosts)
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
  sshAuthorizedKeys =
    { site, ... }:
    lib.mapAttrsToList (_: peer: peer.keys.user) site.hosts |> lib.remove null |> lib.uniqueStrings;
  sshLoginKeys = local: sshAuthorizedKeys local ++ lib.attrValues local.user.sshClients;

  # --- [SERVER_SETTINGS] -----------------------------------------------------------------

  sshdSettings =
    { network, ... }:
    {
      MaxSessions = 64;
    }
    // lib.optionalAttrs (network.tailnet.cidrs != [ ]) {
      PerSourcePenaltyExemptList = lib.concatStringsSep "," network.tailnet.cidrs;
    };
  renderSshdConfig =
    site: lib.concatMapAttrsStringSep "" (key: value: "${key} ${toString value}\n") (sshdSettings site);

  # --- [CODEX] --------------------------------------------------------------------------

  # The calling process keeps the model session. Each peer serves tools over SSH stdio.
  sshEnvironments = site: source: {
    environments =
      lib.getAttrs source.peers site.hosts
      |> lib.filterAttrs (
        _: peer:
        peer.modality == "vm-parallels"
        || lib.any (role: lib.elem role peer.roles) [
          "workstation"
          "agent-host"
        ]
      )
      |> lib.mapAttrsToList (
        name: _: {
          id = name;
          program = "ssh";
          args = [
            "-T"
            name
            "codex exec-server --listen stdio"
          ];
        }
      );
  };

  # --- [CLIENT_BLOCKS] ------------------------------------------------------------------

  sshValue = value: { bool = lib.boolToYesNo value; }.${builtins.typeOf value} or (toString value);
  # Blocks keep their list order, since ssh_config applies the first value it reads for each keyword
  renderSshConfig = lib.concatMapStringsSep "\n" (
    block:
    "Host ${block.pattern}\n"
    + lib.concatMapAttrsStringSep "" (key: value: "  ${key} ${sshValue value}\n") block.settings
  );
  sshClientBlocks =
    { hosts, network, ... }:
    source:
    let
      peers = lib.attrVals source.peers hosts;
      guests = builders hosts;
      # Win32-OpenSSH has no connection sharing.
      multiplex = lib.optionalAttrs (source.class != "windows");
    in
    map (peer: {
      pattern = "${peer.name} ${peer.fqdn}";
      settings = {
        HostName = peer.fqdn;
        User = peer.user;
      };
    }) peers
    ++ lib.concatMap (
      peer:
      lib.optionals peer.deploy [
        {
          pattern = "${peer.name}-direct ${peer.name}.${network.domain}";
          settings.HostName = peer.address;
        }
        {
          pattern = lib.concatStringsSep " " (
            [
              "${peer.name}-direct"
              "${peer.name}.${network.domain}"
            ]
            ++ peer.addresses
          );
          settings = {
            User = "root";
          }
          // multiplex { ControlPath = "none"; };
        }
      ]
    ) peers
    ++ lib.mapAttrsToList (name: guest: {
      pattern =
        "${name}-builder"
        + lib.optionalString (
          source.launchHost == name || lib.length (lib.attrNames guests) == 1
        ) " linux-builder";
      settings = {
        ProxyJump = name;
        HostName = "127.0.0.1";
        HostKeyAlias = "${name}-builder";
        Port = guest.virtualisation.darwin-builder.hostPort;
        User = hosts.${name}.user;
        ConnectTimeout = 60;
      };
    }) (removeAttrs guests [ source.name ])
    ++ [
      {
        pattern = "github.com";
        settings.User = "git";
      }
      {
        pattern = "*";
        settings = {
          BatchMode = true;
          ConnectTimeout = 10;
          ServerAliveInterval = 15;
          ExitOnForwardFailure = true;
          IdentityAgent = "none";
        }
        // multiplex {
          ControlMaster = "auto";
          ControlPath = "/tmp/ssh-%i-%C";
          ControlPersist = "10m";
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
      renderSshdConfig
      sshAuthorizedKeys
      sshClientBlocks
      sshEnvironments
      sshKnownHosts
      sshLoginKeys
      ;
  };

  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, lib, ... }:
      let
        builderHosts =
          config.nix.buildMachines
          |> lib.filter (machine: machine.protocol != null)
          |> map (machine: machine.hostName)
          |> lib.unique;
      in
      {
        imports = [ siteOptions ];

        # --- [CLIENT]

        programs.ssh.knownHosts = sshKnownHosts config.local.site;
        # NixOS renders extraConfig before its ordered Host blocks.
        programs.ssh.extraConfig = lib.mkBefore (
          ''
            Match sessiontype subsystem,none
              ControlPath none
            Match command "rsync --server*,docker *dial-stdio*,nix-daemon --stdio*,nix-store --serve*"
              ControlPath none
          ''
          + lib.optionalString (builderHosts != [ ]) ''
            Match localuser root originalhost ${lib.concatStringsSep "," builderHosts}
              ServerAliveInterval 5
          ''
        );

        # --- [REMOTE_LOGIN]

        services.openssh.enable = lib.mkDefault true;
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, ... }:
      {

        # --- [CLIENT]

        programs.ssh.extraConfig = renderSshConfig (sshClientBlocks config.local.site config.local.host);

        # --- [REMOTE_LOGIN]

        services.openssh.extraConfig = renderSshdConfig config.local.site + ''
          AuthenticationMethods publickey
          AuthorizedKeysFile none
        '';

        # --- [KEY_EXCHANGE]

        # Apple's crypto.conf pins ecdh-sha2-nistp256 first in 100-macos.conf, and an earlier drop-in wins for client and server alike
        environment.etc =
          lib.genAttrs [ "ssh/ssh_config.d/090-kex.conf" "ssh/sshd_config.d/090-kex.conf" ]
            (_: {
              text = "KexAlgorithms ^mlkem768x25519-sha256\n";
            });
      };

    darwin.linux-builder =
      { config, ... }:
      {
        nix.linux-builder.config.services.openssh.settings = sshdSettings config.local.site;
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
            settings = sshdSettings config.local.site // {
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
              StreamLocalBindUnlink = true;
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

    homeManager.dev =
      { config, pkgs, ... }:
      {
        home.file.".codex/environments.toml".source = (pkgs.formats.toml { }).generate "environments.toml" (
          sshEnvironments config.local.site config.local.host
        );
      };

    homeManager.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
        inherit (config.local.site) hosts;
        inherit (config.local.site.network.tailnet) magicDnsSuffix;
        agentPeers =
          removeAttrs hosts [ host.name ] |> lib.filterAttrs (_: peer: lib.elem "agent-host" peer.roles);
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
          identityFile = mkDerived lib.types.str host.keys.identityFile;
        };

        # --- [DEFINITIONS]

        config.local.directories."700" = [ (dirOf host.keys.identityFile) ];

        # --- [SSH]

        # Peer blocks and connection sharing live in the system client file every account reads
        config.programs.ssh = {
          enable = true;
          enableDefaultConfig = false;
          package = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin pkgs.openssh;
          settings."*" = {
            StrictHostKeyChecking = "accept-new";
          }
          // lib.optionalAttrs (magicDnsSuffix != null) {
            CanonicalizeHostname = true;
            CanonicalizeMaxDots = 0;
            CanonicalDomains = [ magicDnsSuffix ];
          };
        };
      };
  };
}
