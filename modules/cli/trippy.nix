{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.trippy =
    {
      formatFile,
      lib,
      pkgFor,
      pkgs,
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
          // {
            frequency-chart-bar-color = roles.accent.structural.bare;
            samples-chart-color = roles.accent.tertiary.bare;
            samples-chart-lost-color = roles.state.danger.bare;
          };
      };
    in
    {
      package = lib.mkDefault (pkgFor "trippy");
      env.XDG_CONFIG_HOME = pkgs.linkFarm "trippy-config" {
        "trippy/trippy.toml" = formatFile "toml" pkgs "trippy.toml" settings;
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.trippy ];
    };
}
