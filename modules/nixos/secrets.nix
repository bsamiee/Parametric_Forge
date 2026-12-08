{ inputs, ... }:
{
  flake.modules.nixos.base =
    { config, lib, ... }:
    let
      inherit (config.local) user;
      inherit (config.local.env) machineSecrets;
      opnix = config.services.onepassword-secrets;

      # --- [CONSUMERS] ------------------------------------------------------------------

      # Units name their secrets by list or by attribute set of restart settings
      consumers = lib.unique (
        lib.concatMap (row: if lib.isList row.services then row.services else lib.attrNames row.services) (
          lib.attrValues opnix.secrets ++ lib.attrValues opnix.templates
        )
      );
    in
    {
      imports = [ inputs.opnix.nixosModules.default ];

      # --- [OPNIX] ----------------------------------------------------------------------

      services.onepassword-secrets = {
        enable = opnix.secrets != { };
        tokenFile = machineSecrets.opServiceAccount;
        # opnix regroups the token to onepassword-secrets, which the user's own op reads need
        users = [ user.username ];
        # Its path watcher reruns opnix on each write opnix makes into the watched directory
        systemdIntegration.changeDetection.enable = false;
      };

      # --- [UNITS] ----------------------------------------------------------------------

      # A system installed without the token, as the install test is, skips each consumer in place of failing it
      systemd.services = lib.genAttrs consumers (_: {
        unitConfig.ConditionPathExists = [ machineSecrets.opServiceAccount ];
      });
    };
}
