{ config, ... }:
let
  inherit (config.local) fleet;
in
{
  flake.modules.generic.core =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      adminKeys = fleet.adminUsers |> lib.attrValues |> map (u: u.sshPublicKey);
      primaryKeys = lib.optional (user != null) user.sshPublicKey;
      operatorKeys = lib.unique (primaryKeys ++ adminKeys);
      extraAdmins = lib.filterAttrs (n: _: user == null || n != user.username) fleet.adminUsers;
      mkLinuxUser = u: keys: {
        isNormalUser = true;
        description = u.fullName;
        shell = pkgs.zsh;
        extraGroups = [
          "wheel"
        ]
        ++ lib.optionals (host.kind == "nixos-workstation") [
          "networkmanager"
          "video"
        ];
        openssh.authorizedKeys.keys = keys;
      };
    in
    {
      users.users =
        lib.optionalAttrs (host.isDarwin && user != null) {
          ${user.username} = {
            inherit (user) home;
            openssh.authorizedKeys.keys = primaryKeys;
          };
        }
        // lib.optionalAttrs (!host.isDarwin) (
          {
            root.openssh.authorizedKeys.keys = operatorKeys;
          }
          // lib.optionalAttrs (user != null) {
            ${user.username} = mkLinuxUser user operatorKeys // {
              inherit (user) home;
              linger = true;
            };
          }
          // lib.mapAttrs (_: u: mkLinuxUser u [ u.sshPublicKey ]) extraAdmins
        );
    };
}
