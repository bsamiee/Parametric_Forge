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
      sysctl = {
        "kern.maxvnodes" = 1048576;
        "kern.ipc.somaxconn" = 2048;
      };
      maxfiles = {
        soft = 65536;
        hard = "unlimited";
      };
    in
    {

      # --- [SYSTEM] ---------------------------------------------------------------------

      config.documentation.enable = false;
      config.programs.info.enable = false;
      config.system.tools = {
        darwin-uninstaller.enable = false;
        darwin-option.enable = false;
      };
      config.system.defaults.SoftwareUpdate.AutomaticallyInstallMacOSUpdates = false;

      # --- [POWER] ----------------------------------------------------------------------

      config.power = {
        sleep = {
          display = 30;
          computer = "never";
        };
        restartAfterFreeze = true;
      };
      config.system.activationScripts.postActivation.text = ''
        [[ ''${ /usr/bin/pmset -g cap; } != *highpowermode* ]] || /usr/bin/pmset -c powermode 2
      '';

      config.services.onepassword-secrets.secrets.previewCA.reference = refs.PREVIEW_CA.ref;
      config.launchd.daemons.preview-trust.serviceConfig =
        let
          certificate = config.services.onepassword-secrets.secretPaths.previewCA;
        in
        {
          RunAtLoad = true;
          WatchPaths = [ certificate ];
          ProgramArguments = [
            "/usr/bin/security"
            "add-trusted-cert"
            "-d"
            "-r"
            "trustRoot"
            "-p"
            "ssl"
            "-k"
            "/Library/Keychains/System.keychain"
            certificate
          ];
        };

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
          /usr/sbin/sysctl -w ${
            sysctl |> lib.mapAttrsToList (k: v: "${k}=${toString v}") |> lib.escapeShellArgs
          }
          /bin/launchctl limit maxfiles ${toString maxfiles.soft} ${maxfiles.hard}
        '';
        serviceConfig = {
          RunAtLoad = true;
          StandardErrorPath = "/var/log/sysctl-tuning.log";
        };
      };
    };
}
