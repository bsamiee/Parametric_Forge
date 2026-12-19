{
  lib,
  portOptions,
  self,
  siteOptions,
  ...
}:
let

  # --- [DEPLOY_LOGIN] -------------------------------------------------------------------

  deployUser = peer: self.nixosConfigurations.${peer.name}.config.users.users.root.name;

  # --- [KEYS] ---------------------------------------------------------------------------

  sshHostAddresses =
    peer:
    lib.uniqueStrings (peer.addresses ++ lib.optional (peer.install != null) peer.install.address);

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
          ++ lib.optional (peer.publicDns) "${name}.${network.domain}"
          ++ sshHostAddresses peer;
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
  sshLoginKeys = local: sshAuthorizedKeys local ++ local.user.sshClientKeys;

  # --- [SERVER_SETTINGS] ----------------------------------------------------------------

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

  # --- [CLIENT_BLOCKS] ------------------------------------------------------------------

  sshValue = value: { bool = lib.boolToYesNo value; }.${builtins.typeOf value} or (toString value);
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
      multiplex = lib.optionalAttrs (source.class != "windows");
      port =
        peer:
        lib.optionalAttrs (peer.class == "nixos") {
          Port = lib.head self.nixosConfigurations.${peer.name}.config.services.openssh.ports;
        };
    in
    map (peer: {
      pattern = "${peer.name} ${peer.fqdn}";
      settings = {
        HostName = peer.fqdn;
        User = peer.user;
      }
      // port peer;
    }) peers
    ++ lib.concatMap (
      peer:
      lib.optionals (peer.install != null) [
        {
          pattern = "${peer.name}-direct ${peer.name}.${network.domain}";
          settings.HostName = peer.install.address;
        }
        {
          pattern = lib.concatStringsSep " " (
            [
              "${peer.name}-direct"
              "${peer.name}.${network.domain}"
            ]
            ++ sshHostAddresses peer
          );
          settings = {
            User = deployUser peer;
          }
          // port peer
          // multiplex { ControlPath = "none"; };
        }
      ]
    ) peers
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
      deployUser
      renderKnownHosts
      renderSshConfig
      renderSshdConfig
      sshAuthorizedKeys
      sshClientBlocks
      sshKnownHosts
      sshLoginKeys
      ;
  };

  flake.modules = {

    # --- [GENERIC]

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
        programs.ssh.extraConfig = lib.mkBefore (
          ''
            Match sessiontype subsystem,none
              ControlPath none
            Match command "rsync --server*,nix-daemon --stdio*,nix-store --serve*"
              ControlPath none
          ''
          + lib.optionalString (builderHosts != [ ]) ''
            Match localuser root originalhost ${lib.concatStringsSep "," builderHosts}
              ControlPath none
              ServerAliveInterval 5
          ''
        );

        # --- [REMOTE_LOGIN]

        services.openssh.enable = lib.mkDefault true;
      };

    # --- [DARWIN]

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

        environment.etc =
          lib.genAttrs [ "ssh/ssh_config.d/090-kex.conf" "ssh/sshd_config.d/090-kex.conf" ]
            (_: {
              text = "KexAlgorithms ^mlkem768x25519-sha256\n";
            });
      };

    # --- [NIXOS]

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
          programs.ssh.extraConfig = ''
            Match localuser root
              IdentityFile ${config.local.host.keys.identityFile}
          '';

          # --- [OPENSSH]

          services.openssh = {
            authorizedKeysInHomedir = false;
            settings = sshdSettings config.local.site // {
              PasswordAuthentication = false;
              KbdInteractiveAuthentication = false;
              StreamLocalBindUnlink = true;
              AcceptEnv = [
                "LANG"
                "LC_*"
              ];
            };
          };

          # --- [PORTS]

          services.openssh.openFirewall = false;
          local.listeners.openssh = lib.mkIf config.services.openssh.enable (
            map (port: {
              inherit port;
              address = "*";
              public = config.local.host.install != null;
            }) config.services.openssh.ports
          );

          # --- [OOM]

          systemd.services.sshd.serviceConfig = lib.mkIf config.services.openssh.enable {
            MemoryMin = lib.mkDefault "64M";
            ManagedOOMPreference = lib.mkDefault "omit";
          };
        };

      # --- [ROLE_SERVER]

      role-server =
        { config, lib, ... }:
        {

          # --- [HOST_KEY]

          systemd.tmpfiles.settings.ssh.${dirOf (lib.head config.services.openssh.hostKeys).path}.d = {
            mode = "0755";
            user = config.users.users.root.name;
            group = config.users.groups.root.name;
          };

          services.openssh.hostKeys = lib.mkForce [
            {
              path = "/var/lib/ssh/ssh_host_ed25519_key";
              type = "ed25519";
            }
          ];
        };
    };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
        inherit (config.local.site.network.tailnet) magicDnsSuffix;
      in
      {
        imports = [ siteOptions ];

        # --- [DEFINITIONS]

        config.local.directories."700" = [ (dirOf host.keys.identityFile) ];

        # --- [SSH]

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
