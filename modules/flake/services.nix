{ config, lib, ... }:
let
  inherit (config.local) network;

  # --- [LAUNCHD] ------------------------------------------------------------------------

  launchdJob =
    {
      name,
      argv,
      logDir,
      lowPriority ? false,
      extra,
    }:
    {
      Label = "${network.reverseDns}.${name}";
      ProgramArguments = argv;
      ProcessType = "Background";
    }
    // lib.optionalAttrs (logDir != null) {
      StandardOutPath = "${logDir}/${name}.log";
      StandardErrorPath = "${logDir}/${name}.log";
    }
    // lib.optionalAttrs lowPriority {
      LowPriorityIO = true;
      LowPriorityBackgroundIO = true;
    }
    // extra;

  # --- [USER_SERVICES] ------------------------------------------------------------------

  mkUserService =
    {
      name,
      argv,
      description,
      daily ? null,
      lowPriority ? false,
    }:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      isDaemon = daily == null;
      pad2 = lib.fixedWidthNumber 2;
    in
    {
      launchd.agents.${name} = lib.mkIf isDarwin {
        enable = true;
        waitForNixStore = false;
        config = launchdJob {
          inherit name argv lowPriority;
          logDir = if isDaemon then null else "${config.home.homeDirectory}/Library/Logs";
          extra =
            if isDaemon then
              {
                RunAtLoad = true;
                KeepAlive = true;
              }
            else
              {
                StartCalendarInterval = [
                  {
                    Hour = daily.hour;
                    Minute = daily.minute;
                  }
                ];
              };
        };
      };

      systemd.user = lib.mkIf isLinux (
        {
          services.${name} = {
            Unit.Description = description;
            Service = {
              ExecStart = lib.hm.strings.escapeSystemdExecArgs argv;
            }
            // (
              if isDaemon then
                {
                  Restart = "always";
                  RestartSec = 5;
                }
              else
                { Type = "oneshot"; }
            )
            // lib.optionalAttrs lowPriority {
              Nice = 10;
              IOSchedulingClass = "idle";
            };
          }
          // lib.optionalAttrs isDaemon { Install.WantedBy = [ "default.target" ]; };
        }
        // lib.optionalAttrs (!isDaemon) {
          timers.${name} = {
            Unit.Description = "${description} timer";
            Timer = {
              OnCalendar = "*-*-* ${pad2 daily.hour}:${pad2 daily.minute}:00";
              Persistent = true;
            };
            Install.WantedBy = [ "timers.target" ];
          };
        }
      );
    };
in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit launchdJob mkUserService; };
}
