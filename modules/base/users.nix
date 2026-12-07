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
          inherit (user) home;
          openssh.authorizedKeys.keys = keys;
        }
        // lib.optionalAttrs (!host.isDarwin) {
          isNormalUser = true;
          description = user.fullName;
          shell = pkgs.zsh;
          extraGroups = [ "wheel" ];
          linger = true;
        };
      }
      // lib.optionalAttrs (!host.isDarwin) { root.openssh.authorizedKeys.keys = keys; };
    };
}
