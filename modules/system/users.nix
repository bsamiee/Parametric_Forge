{
  lib,
  mkDerived,
  ...
}:
let
  inherit (lib) mkOption types;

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
        # Linux account uid, one value on every NixOS host so numeric-id copies keep ownership
        uid = mkOption {
          type = types.ints.between 1000 59999;
          default = 1000;
        };
        onePassword = {
          sshKeyItem = mkOption { type = types.str; };
          vault = mkOption { type = types.str; };
          tokenVault = mkOption { type = types.str; };
          serviceAccountItem = mkOption {
            type = types.str;
            default = "OP_SERVICE_ACCOUNT_TOKEN/token";
          };
          # Secret reference of an item path in the token vault
          ref = mkDerived (types.functionTo types.str) (
            path: "op://${config.onePassword.tokenVault}/${path}"
          );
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
                gitEmail = mkOption {
                  type = types.nullOr types.str;
                  default = null;
                };
                # Repository CI reads and writes the private Nix cache
                ciCache = mkOption {
                  type = types.bool;
                  default = false;
                };
              };
            }
          );
          default = { };
        };
        flakeRepository = mkOption { type = types.enum (lib.attrNames config.repositories); };
        flakeAlias = mkOption {
          type = types.nullOr types.str;
          default = null;
        };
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
      tokenVault = "Tokens";
    };
    repositories = {
      Parametric_Forge = {
        doppler = {
          project = "parametric-forge";
          config = "dev_machine";
        };
        ciCache = true;
      };
      Rasm.ciCache = true;
      zirbana.ciCache = true;
    };
    flakeRepository = "Parametric_Forge";
    flakeAlias = "forge";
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
          openssh.authorizedKeys.keys = [ user.sshPublicKey ];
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
            inherit (user) uid;
            description = user.fullName;
            shell = config.programs.zsh.package;
            extraGroups = [ "wheel" ];
            linger = host.homeManager;
          };
          root = {
            openssh.authorizedKeys.keys = [ user.sshPublicKey ];
            # Provider console logs in with this install-placed hash when neither SSH path answers
            hashedPasswordFile = lib.mkIf host.deploy config.local.machineSecrets.rootPassword;
          };
        };
      };
  };
}
