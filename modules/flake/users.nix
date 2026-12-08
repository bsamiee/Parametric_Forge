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
              options.doppler = mkOption {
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

  config.local = {
    users.bardiasamiee = {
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
        Parametric_Forge.doppler = {
          project = "parametric-forge";
          config = "dev_machine";
        };
        Rasm.doppler = {
          project = "rasm";
          config = "dev";
        };
      };
      flakeRepository = "Parametric_Forge";
    };
  };
}
