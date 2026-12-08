{
  flake.modules.generic.base =
    { config, ... }:
    let
      inherit (config.local) host user;
    in
    {

      # --- [ACCOUNTS] -------------------------------------------------------------------

      users.users.${user.username} = {
        home = host.homeDir;
        openssh.authorizedKeys.keys = [ user.sshPublicKey ];
      };
    };
}
