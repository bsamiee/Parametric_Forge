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
    };
  };
}
