{ config, ... }:
let
  inherit (config.local) network;
in
{
  flake.modules.nixos.atuin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) user;
      inherit (config.services.onepassword-secrets) secretPaths;
      inherit (network.github) owner;

      # --- [ENDPOINT] -------------------------------------------------------------------

      name = "atuin";

      # --- [OWNER_ACCOUNT] --------------------------------------------------------------

      # Creates the owner on the first start and resets its password on each later one
      ownerAccount =
        let
          server = lib.getExe' config.services.atuin.package "atuin-server";
        in
        pkgs.writeShellScript "atuin-owner-account" ''
          password="$CREDENTIALS_DIRECTORY/password"
          ${server} admin user create --email ${owner}@users.noreply.github.com ${owner} <"$password" \
            || ${server} admin user set-password ${owner} <"$password"
        '';
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.routes.${name}.port = 8888;

      # --- [OPNIX] ----------------------------------------------------------------------

      services.onepassword-secrets.secrets.atuinPassword = {
        reference = user.onePassword.ref "ATUIN_PASSWORD/credential";
        services = [ name ];
      };

      # --- [ATUIN] ----------------------------------------------------------------------

      services.atuin = {
        enable = true;
        # The client's release, which the replaced container ran and whose migrations shaped the restored database
        package = pkgs.local.atuin;
        inherit (config.local.routes.${name}) port;
        database = {
          createLocally = false;
          uri = "sqlite:///var/lib/${name}/atuin.db";
        };
      };
      systemd.services.${name} = {
        environment.RUST_LOG = "warn,atuin_server=info";
        serviceConfig = {
          StateDirectory = name;
          LoadCredential = [ "password:${secretPaths.atuinPassword}" ];
          ExecStartPre = [ ownerAccount ];
        };
      };
    };
}
