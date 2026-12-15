{
  lib,
  mkDerived,
  ...
}:
let
  inherit (lib) mkOption types;

  # Operator's agent-held key, then each peer's own operator key, so every host reaches every other
  authorizedKeys =
    { host, user, site, ... }:
    [ user.sshPublicKey ]
    ++ lib.mapAttrsToList (_: peer: peer.userKey) (
      lib.filterAttrs (name: peer: name != host.name && peer.userKey != null) site.hosts
    );

  # --- [USER_SCHEMA] --------------------------------------------------------------------

  userType = types.submodule (
    { name, config, ... }:
    {
      options = {
        username = mkDerived types.str name;
        fullName = mkOption { type = types.str; };
        personalEmail = mkOption { type = types.str; };
        workEmail = mkOption { type = types.str; };
        sshPublicKey = mkOption { type = types.str; };
        onePassword = {
          sshKeyItem = mkOption { type = types.str; };
          vault = mkOption { type = types.str; };
        };
        signingKey = mkDerived types.str (
          config.sshPublicKey
          |> lib.splitString " "
          |> lib.take 2
          |> lib.concatStringsSep " "
        );
        repositories = mkOption {
          type = types.attrsOf (
            types.submodule {
              options = {
                doppler = mkOption {
                  type = types.nullOr (
                    types.submodule {
                      options = {
                        project = mkOption { type = types.str; };
                        config = mkOption { type = types.str; };
                      };
                    }
                  );
                  default = null;
                };
                # GitHub deployment environments, each open to one branch or tag pattern
                environments = mkOption {
                  type = types.attrsOf (
                    types.attrTag {
                      branchPattern = mkOption { type = types.str; };
                      tagPattern = mkOption { type = types.str; };
                    }
                  );
                  default = { };
                };
                # Workflows keep build caches in the network.cloudflare.buckets.ciCache bucket
                ciCache = mkOption {
                  type = types.bool;
                  default = false;
                };
                # The flake's legacyPackages.<system>.windows-toolchain lists releases the Windows guest installs
                windowsToolchain = mkOption {
                  type = types.bool;
                  default = false;
                };
              };
            }
          );
          default = { };
        };
        flakeRepository = mkOption { type = types.enum (lib.attrNames config.repositories); };
      };
    }
  );
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.users = mkOption { type = types.attrsOf userType; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.users.bardiasamiee = {
    fullName = "Bardia Samiee";
    personalEmail = "b.samiee93@gmail.com";
    workEmail = "b.samiee@mzn-group.com";
    sshPublicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJ13xqqm/BVTzJNN/V0Cukvk4xAentt3qqE525URRqwS Bardia SSH Key";
    onePassword = {
      sshKeyItem = "3mtwmcjq3ywwglpkrdqt25enhe";
      vault = "Personal";
    };
    repositories = {
      Parametric_Forge = {
        doppler = {
          project = "parametric-forge";
          config = "dev_machine";
        };
        environments.pins.branchPattern = "main";
      };
      Rasm = {
        doppler = {
          project = "rasm";
          config = "dev";
        };
        environments = {
          release.branchPattern = "main";
          deploy.branchPattern = "main";
        };
        ciCache = true;
        windowsToolchain = true;
      };
      zirbana = {
        doppler = {
          project = "zirbana";
          config = "dev";
        };
        environments = {
          pins.branchPattern = "main";
          registry.branchPattern = "main";
          release.tagPattern = "v*";
        };
        ciCache = true;
      };
    };
    flakeRepository = "Parametric_Forge";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [GENERIC]

    generic.base =
      { config, ... }:
      let
        inherit (config.local) host user;
      in
      {

        # --- [ACCOUNTS]

        users.users.${user.username} = {
          home = host.homeDir;
          openssh.authorizedKeys.keys = authorizedKeys config.local;
        };
      };

    # --- [DARWIN]

    darwin.base =
      { config, lib, ... }:
      let
        inherit (config.local) host user;
        account = config.users.users.${user.username};
        accountRecord = lib.escapeShellArg "/Users/${account.name}";
        loginShell =
          {
            true = "/run/current-system/sw${account.shell.shellPath}";
            false = account.shell;
          }
          .${lib.boolToString (lib.types.shellPackage.check account.shell)};
      in
      {

        # --- [IDENTITY]

        system.primaryUser = user.username;

        # --- [USER_SHELL]

        users.users.${user.username}.shell = lib.mkDefault host.shell;
        environment.shells = lib.optional (account.shell != null) account.shell;
        # macOS provisions the primary account, and nix-darwin updates only its knownUsers
        system.activationScripts.postActivation.text =
          lib.mkIf (account.shell != null && !lib.elem account.name config.users.knownUsers)
            ''
              [[ ''${ /usr/bin/dscl . -read ${accountRecord} UserShell; } == ${lib.escapeShellArg "UserShell: ${loginShell}"} ]] ||
                /usr/bin/chsh -l /Local/Default -s ${lib.escapeShellArg loginShell} -- ${lib.escapeShellArg account.name}
            '';
      };

    # --- [NIXOS]

    nixos.base =
      { config, lib, ... }:
      let
        inherit (config.local) host user;
      in
      {

        # --- [ACCOUNTS]

        users.users = {
          ${user.username} = {
            isNormalUser = true;
            description = user.fullName;
            shell = config.programs.zsh.package;
            extraGroups = [ "wheel" ];
            linger = host.homeManager || lib.elem "agent-host" host.roles;
          };
          root = {
            openssh.authorizedKeys.keys = authorizedKeys config.local;
            # Provider console logs in with this install-placed hash when neither SSH path answers
            hashedPasswordFile = lib.mkIf host.deploy config.local.machineSecrets.rootPassword;
          };
        };
      };
  };
}
