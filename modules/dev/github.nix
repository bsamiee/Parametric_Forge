{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      settings = config.xdg.configFile."gh/config.yml";
      configDir = "${config.xdg.configHome}/gh";
      configFile = "${configDir}/config.yml";
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.redeploy.cleaners.gh = {
        tier = "fast";
        prune = {
          "${config.xdg.cacheHome}/gh" = 14;
          "${config.xdg.cacheHome}/github-actions" = 14;
        };
      };

      # --- [GH] -------------------------------------------------------------------------

      programs.gh = {
        enable = true;
        settings = {
          git_protocol = "ssh";
          color_labels = "enabled";
          pager = "cat";
          telemetry = "disabled";
          prompt = "disabled";
          spinner = "disabled";
        };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."gh/config.yml".enable = false;

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Use Home Manager's generated settings as defaults for gh config set.
      home.activation.seedGhPreferences = lib.mkIf config.programs.gh.enable (
        lib.hm.dag.entryAfter [ "linkGeneration" ] ''
          if [[ ! -e ${lib.escapeShellArg configFile} && ! -L ${lib.escapeShellArg configFile} ]]; then
            run mkdir -p -- ${lib.escapeShellArg configDir}
            run ${lib.getExe' pkgs.coreutils "cp"} --no-target-directory --update=none --no-preserve=mode -- ${settings.source} ${lib.escapeShellArg configFile}
          fi
        ''
      );
    };
}
