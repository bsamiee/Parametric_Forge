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

in
{

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  _module.args = { inherit launchdJob; };
}
