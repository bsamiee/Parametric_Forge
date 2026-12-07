{
  flake.modules.homeManager.core =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (config.local.theme) palette roles;
      jsonFormat = pkgs.formats.json { };
      colorHex = color: lib.removePrefix "#" color.hex;
      colorKeys = color: keys: lib.genAttrs keys (_: colorHex color);

      gcloud =
        let
          c = pkgs.google-cloud-sdk.components;
        in
        pkgs.google-cloud-sdk.withExtraComponents [
          c.alpha
          c.beta
          c.preview
        ];

      trippyColors =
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
          "settings-dialog-text-color"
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
          frequency-chart-bar-color = colorHex roles.accent.structural;
          samples-chart-color = colorHex roles.accent.tertiary;
          samples-chart-lost-color = colorHex roles.state.danger;
        };
    in
    {
      programs = {
        awscli = {
          enable = true;
          package = pkgFor "awscli2";
        };

        trippy = {
          enable = true;
          forceUserConfig = false;
          settings = {
            trippy.unprivileged = true;
            strategy.addr-family = "system";
            theme-colors = trippyColors;
          };
        };
      };

      home.packages = [
        (pkgFor "curl-impersonate")
        pkgs.dive
        (pkgFor "doctl")
        (pkgFor "gam")
        (pkgFor "gemini-api")
        gcloud
        pkgs.gogcli
        pkgs.grpcurl
        (pkgFor "hostinger")
        pkgs.oha
        pkgs.openssl_4_1
        (pkgFor "powershell")
        (pkgFor "rclone")
        pkgs.regclient.regctl
        (pkgFor "single-file-cli")
        pkgs.ssm-session-manager-plugin
        (pkgFor "tscli")
        pkgs.websocat
        (pkgFor "wireshark-cli")
        pkgs.xh
      ];

      xdg.configFile."xh/config.json".source = jsonFormat.generate "xh-config" {
        default_options = [
          "--follow"
          "--ignore-stdin"
          "--timeout=30"
          "--max-redirects=5"
        ];
      };
    };
}
