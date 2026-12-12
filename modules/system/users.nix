{ lib, ... }:
let
  inherit (lib) mkOption types;

  # --- [USER_SCHEMA] --------------------------------------------------------------------

  userType = types.submodule (
    { name, config, ... }:
    {
      options = {
        username = mkOption {
          type = types.str;
          default = name;
          readOnly = true;
        };
        fullName = mkOption { type = types.str; };
        personalEmail = mkOption { type = types.str; };
        workEmail = mkOption { type = types.str; };
        sshPublicKey = mkOption { type = types.str; };
        onePassword = {
          sshKeyItem = mkOption { type = types.str; };
          vault = mkOption { type = types.str; };
          tokenVault = mkOption { type = types.str; };
          serviceAccountItem = mkOption {
            type = types.str;
            default = "OP_SERVICE_ACCOUNT_TOKEN/token";
          };
          # Secret reference of an item path in the token vault
          ref = mkOption {
            type = types.functionTo types.str;
            readOnly = true;
            default = path: "op://${config.onePassword.tokenVault}/${path}";
          };
        };
        signingKey = mkOption {
          type = types.str;
          readOnly = true;
          default =
            config.sshPublicKey
            |> lib.splitString " "
            |> lib.take 2
            |> lib.concatStringsSep " ";
        };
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
                ciCache = mkOption {
                  type = types.submodule {
                    options = {
                      enable = mkOption {
                        type = types.bool;
                        default = false;
                      };
                      writeRefs = mkOption {
                        type = types.listOf types.str;
                        default = [
                          "refs/heads/main"
                          "refs/heads/update/*"
                          "refs/tags/v*"
                        ];
                      };
                      pinRefs = mkOption {
                        type = types.listOf types.str;
                        default = [ "refs/heads/main" ];
                      };
                      extraPins = mkOption {
                        type = types.listOf types.str;
                        default = [ ];
                      };
                    };
                  };
                  default = { };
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
        ciCache = {
          enable = true;
          extraPins = [ "host-*" ];
        };
      };
      Rasm.ciCache.enable = true;
      zirbana.ciCache.enable = true;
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
      in
      {

        # --- [IDENTITY]

        system.primaryUser = user.username;

        # --- [USER_SHELL]

        system.activationScripts.postActivation.text = ''
          [[ ''${ /usr/bin/dscl . -read /Users/${user.username} UserShell; } == "UserShell: "${lib.escapeShellArg host.shell} ]] \
            || /usr/bin/dscl . -create /Users/${user.username} UserShell ${lib.escapeShellArg host.shell}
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
            linger = host.homeManager;
          };
          root = {
            openssh.authorizedKeys.keys = [ user.sshPublicKey ];
            # The provider console logs in with this install-placed hash when neither SSH path answers
            hashedPasswordFile = lib.mkIf host.deploy config.local.machineSecrets.rootPassword;
          };
        };
      };
  };
}
