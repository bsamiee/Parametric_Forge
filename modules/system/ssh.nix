{
  lib,
  self,
  ...
}:
let

  # --- [DEPLOY_LOGIN] -------------------------------------------------------------------

  deployUser =
    peer:
    {
      darwin = peer.user;
      nixos = self.nixosConfigurations.${peer.name}.config.users.users.root.name;
    }
    .${peer.class};

  # --- [KEYS] ---------------------------------------------------------------------------

  sshKnownHosts =
    { hosts, ... }:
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
  sshLoginKeys = local: sshAuthorizedKeys local ++ local.user.sshClientKeys;

  # --- [SERVER_SETTINGS] ----------------------------------------------------------------

  sshdSettings =
    { network, ... }:
    {
      ClientAliveInterval = 60;
      MaxSessions = 64;
      PerSourcePenaltyExemptList = lib.concatStringsSep "," network.tailnet.cidrs;
    };
  renderSshdConfig =
    site: lib.concatMapAttrsStringSep "" (key: value: "${key} ${toString value}\n") (sshdSettings site);

  # --- [CLIENT] -------------------------------------------------------------------------

  renderSshConfig =
    { hosts, network, ... }:
    source:
    lib.concatMapAttrsStringSep "" (user: peers: ''
      Host ${lib.concatStringsSep " " peers}
        User ${user}
        CanonicalizeHostname yes
        CanonicalDomains ${network.tailnet.magicDnsSuffix}
    '') (lib.groupBy (name: hosts.${name}.user) source.peers)
    + lib.optionalString source.homeManager ''
      Match localuser ${source.user}
        StrictHostKeyChecking accept-new
    ''
    + ''
      Host *
        BatchMode yes
        ConnectTimeout 10
        ServerAliveInterval 15
        ExitOnForwardFailure yes
        IdentityAgent none
    ''
    + lib.optionalString (source.class != "windows") ''
      Match !sessiontype subsystem,none !command "rsync --server*"
        ControlMaster auto
        ControlPath /tmp/ssh-%i-%C
        ControlPersist 10m
    ''
    + ''
      Match originalhost github.com
        User git
    '';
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

        # --- [CLIENT]

        programs.ssh.knownHosts = sshKnownHosts config.local.site;
        programs.ssh.extraConfig =
          lib.optionalString (builderHosts != [ ]) ''
            Match localuser root originalhost ${lib.concatStringsSep "," builderHosts}
              ControlPath none
              ServerAliveInterval 5
          ''
          + lib.optionalString (config.local.host.class == "nixos") ''
            Match localuser root
              IdentityFile ${config.local.host.keys.identityFile}
          ''
          + renderSshConfig config.local.site config.local.host;

        # --- [REMOTE_LOGIN]

        services.openssh.enable = lib.mkDefault true;
      };

    # --- [DARWIN]

    darwin.base =
      { config, lib, ... }:
      {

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
        { config, ... }:
        {

          # --- [CLIENT]

          programs.ssh.systemd-ssh-proxy.enable = false;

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
          local.listeners.openssh = map (port: {
            inherit port;
            address = "*";
            public = true;
          }) config.services.openssh.ports;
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

    homeManager.darwin = { pkgs, ... }: { home.packages = [ pkgs.openssh ]; };
  };
}
