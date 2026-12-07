{
  flake.modules.generic.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
    in
    {
      # --- [ACCOUNT] --------------------------------------------------------------------
      users.users.${user.username} = {
        home = lib.mkIf host.isDarwin host.homeDir;
        openssh.authorizedKeys.keys = [ user.sshPublicKey ];
      };
    };
}
