{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) host user;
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
        root = {
          openssh.authorizedKeys.keys = [ user.sshPublicKey ];
          # The provider console logs in with this install-placed hash when neither SSH path answers
          hashedPasswordFile = lib.mkIf host.isVps config.local.env.machineSecrets.rootPassword;
        };
      };
    };
}
