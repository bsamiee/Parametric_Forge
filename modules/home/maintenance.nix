{
  flake.modules.homeManager = {

    # --- [BASE] -------------------------------------------------------------------------

    base =
      { lib, ... }:
      {

        # --- [OPTIONS]

        # Tasks run in redeploy clean with coreutils, findutils, prune DAYS DIR..., and status
        options.local.maintenance.tasks = lib.mkOption {
          type = lib.types.attrsOf lib.types.lines;
          default = { };
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin =
      { config, lib, ... }:
      {

        # --- [DEFINITIONS]

        local.maintenance.tasks = {
          derived-data = ''
            /usr/bin/pgrep -qx Xcode || prune 7 ${lib.escapeShellArg "${config.home.homeDirectory}/Library/Developer/Xcode/DerivedData"}/{ModuleCache.noindex,SDKExplicitPrecompiledModules,CMAKE_TRY_COMPILE-*,CompilerIdCXX-*}
          '';
          logs = ''
            logs=${lib.escapeShellArg config.local.host.logDir}
            find "$logs" -mindepth 1 \( -type f \( -mtime +14 -o -size +50M -mtime +7 \) -o -type d -empty -path "$logs/*/*" \) -delete || status=$?
          '';
        };
      };
  };
}
