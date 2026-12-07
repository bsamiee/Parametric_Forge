{
  flake.modules.generic.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      keys = [ user.sshPublicKey ];
    in
    {
      # --- [ACCOUNTS] -------------------------------------------------------------------
      users.users = {
        ${user.username} = {
          openssh.authorizedKeys.keys = keys;
        }
        // (
          if host.isDarwin then
            { home = host.homeDir; }
          else
            {
              isNormalUser = true;
              description = user.fullName;
              shell = pkgs.zsh;
              extraGroups = [ "wheel" ];
              linger = true;
            }
        );
      }
      // lib.optionalAttrs (!host.isDarwin) { root.openssh.authorizedKeys.keys = keys; };
    };
}
