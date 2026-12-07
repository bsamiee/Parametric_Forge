{
  flake.modules.nixos.base =
    { config, ... }:
    let
      inherit (config.local) user;
    in
    {

      # --- [ACCOUNTS] -------------------------------------------------------------------

      users.users = {
        ${user.username} = {
          isNormalUser = true;
          description = user.fullName;
          shell = config.programs.zsh.package;
          extraGroups = [ "wheel" ];
          linger = true;
        };
        root.openssh.authorizedKeys.keys = [ user.sshPublicKey ];
      };

      # --- [SUDO] -----------------------------------------------------------------------

      security.sudo.wheelNeedsPassword = false;
    };
}
