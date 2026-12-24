{ config, ... }:
let
  inherit (config.local.secrets) refs;
in
{
  local.secrets.refs.PREVIEW_CA.field = "notesPlain";
  flake.modules.darwin.base =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.power) batterySleep;
      sysctl = {
        "kern.maxvnodes" = 1048576;
        "kern.ipc.somaxconn" = 2048;
      };
      supersededSysctlHash = builtins.hashString "sha256" (lib.generators.toKeyValue { } sysctl);
      previewCA = config.services.onepassword-secrets.secretPaths.previewCA;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.power.batterySleep = lib.mkOption {
        type = lib.types.nullOr lib.types.ints.positive;
        default = null;
        description = "Idle minutes before sleep on battery power. A null value keeps the system setting.";
      };

      # --- [SYSTEM] ---------------------------------------------------------------------

      config.documentation.enable = false;
      config.programs.info.enable = false;
      config.system.tools = {
        darwin-uninstaller.enable = false;
        darwin-option.enable = false;
      };
      config.system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

      # --- [POWER] ----------------------------------------------------------------------

      config.power.restartAfterFreeze = true;
      config.system.activationScripts.postActivation.text = lib.concatLines (
        [
          "[[ \${ /usr/bin/pmset -g cap; } != *highpowermode* ]] || /usr/bin/pmset -c powermode 2"
          "/usr/bin/pmset -c displaysleep 30 sleep 0"
        ]
        ++
          lib.optional (batterySleep != null)
            "[[ \${ /usr/bin/pmset -g custom; } != *'Battery Power:'* ]] || /usr/bin/pmset -b sleep ${toString batterySleep}"
        ++ [
          "[[ ! -f /etc/sysctl.conf || -L /etc/sysctl.conf ]] || [[ \${ /usr/bin/shasum -a 256 /etc/sysctl.conf; } != ${supersededSysctlHash}\\ * ]] || /bin/rm -f -- /etc/sysctl.conf"
          "[[ ! -r ${previewCA} ]] || /usr/bin/security verify-cert -q -c ${previewCA} ||"
          "  /usr/bin/security add-trusted-cert -d -r trustRoot -p ssl -p basic -k /Library/Keychains/System.keychain ${previewCA}"
        ]
      );

      config.services.onepassword-secrets.secrets.previewCA.reference = refs.PREVIEW_CA.ref;

      # --- [LOG_ROTATION] ---------------------------------------------------------------

      config.system.newsyslog = {
        enable = true;
        files.launchd =
          let
            rotation = {
              count = 3;
              size = "1024";
              flags = [
                "N"
                "Z"
              ];
            };
          in
          lib.optional host.homeManager (
            rotation
            // {
              logfilename = "${host.logDir}/launchd/*.log";
              owner = user.username;
              group = host.userGroup;
              mode = "640";
              flags = [ "G" ] ++ rotation.flags;
            }
          )
          ++ (
            config.launchd.daemons
            |> lib.attrValues
            |> lib.concatMap (d: [
              (d.serviceConfig.StandardOutPath or null)
              (d.serviceConfig.StandardErrorPath or null)
            ])
            |> lib.remove null
            |> lib.unique
            |> map (logfilename: rotation // { inherit logfilename; })
          );
      };

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.daemons.sysctl-tuning = {
        script = ''
          set -eu
          /usr/sbin/sysctl -w ${
            sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs
          }
          /bin/launchctl limit maxfiles 65536 unlimited
        '';
        serviceConfig = {
          RunAtLoad = true;
          StandardErrorPath = "/var/log/sysctl-tuning.log";
        };
      };
    };
}
