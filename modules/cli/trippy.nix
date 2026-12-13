let
  configFile = "trippy/trippy.toml";
in
{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.trippy =
    {
      lib,
      pkgFor,
      theme,
      ...
    }:
    let
      inherit (theme) palette roles;
      colorKeys = color: keys: lib.genAttrs keys (_: color.bare);
      settings = {
        trippy.unprivileged = true;
        strategy.addr-family = "system";
        theme-colors =
          colorKeys roles.surface.base [
            "bg-color"
            "map-info-panel-bg-color"
          ]
          // colorKeys roles.ui.border [
            "border-color"
            "map-info-panel-border-color"
          ]
          // colorKeys roles.surface.raised [
            "hops-table-header-bg-color"
            "help-dialog-bg-color"
            "settings-dialog-bg-color"
            "settings-table-header-bg-color"
            "info-bar-bg-color"
          ]
          // colorKeys roles.accent.primary [
            "hops-table-header-text-color"
            "settings-table-header-text-color"
          ]
          // colorKeys roles.focus.active [
            "hops-chart-selected-color"
            "flows-chart-bar-selected-color"
            "map-selected-color"
          ]
          // colorKeys palette.yellow [
            "flows-chart-text-current-color"
            "map-radius-color"
          ]
          // colorKeys roles.text.primary [
            "text-color"
            "hops-table-row-active-text-color"
            "frequency-chart-text-color"
            "help-dialog-text-color"
            "settings-table-row-text-color"
            "map-world-color"
            "map-info-panel-text-color"
            "info-bar-text-color"
          ]
          // colorKeys roles.text.muted [
            "tab-text-color"
            "hops-table-row-inactive-text-color"
            "hops-chart-unselected-color"
            "hops-chart-axis-color"
            "flows-chart-bar-unselected-color"
            "flows-chart-text-non-current-color"
            "settings-tab-text-color"
          ]
          // theme.bareOf {
            frequency-chart-bar-color = roles.accent.structural;
            samples-chart-color = roles.accent.tertiary;
            samples-chart-lost-color = roles.state.danger;
          };
      };
    in
    {
      package = lib.mkDefault (pkgFor "trippy");
      constructFiles.preferences = {
        relPath = "etc/${configFile}";
        format = "toml";
        value = settings;
      };
      env.XDG_CONFIG_HOME = "${placeholder "out"}/etc";
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      target = "${config.xdg.configHome}/${configFile}";
      defaults = pkgs.wrapped.trippy.configuration.constructFiles.preferences.outPath;
    in
    {
      # --- [TRIPPY]

      programs.trippy = {
        enable = true;
        forceUserConfig = lib.mkDefault false;
      };

      # --- [ACTIVATION]

      local.initialFiles.trippy =
        lib.mkIf (config.programs.trippy.enable && config.programs.trippy.package != null)
          {
            inherit target;
            source = defaults;
          };
    };
}
