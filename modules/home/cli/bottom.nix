{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (config.local) host theme;
      inherit (theme) palette roles;
      hasBattery = host.hasBattery or host.isDarwin;
    in
    {
      programs = {
        # --- [BOTTOM] -------------------------------------------------------------------
        bottom = {
          enable = true;
          package = pkgFor "bottom";
          settings = {
            flags = {
              rate = 2000;
              table_gap = "none";
              show_table_scroll_position = true;
              retention = "5m";
            }
            // lib.optionalAttrs hasBattery {
              battery = true;
            };
            styles = {
              widgets = {
                border_color = roles.focus.inactive.hex;
                selected_border_color = roles.focus.active.hex;
                widget_title.color = roles.accent.primary.hex;
                text.color = roles.text.primary.hex;
                selected_text = {
                  color = roles.text.inverse.hex;
                  bg_color = roles.focus.active.hex;
                };
                disabled_text.color = roles.text.muted.hex;
              };
              tables.headers = {
                color = roles.accent.primary.hex;
                bold = true;
              };
              graphs = {
                graph_color = roles.surface.selected.hex;
                legend_text.color = roles.accent.primary.hex;
              };
              cpu = {
                all_entry_color = roles.accent.primary.hex;
                avg_entry_color = roles.accent.tertiary.hex;
                cpu_core_colors = map (c: c.hex) [
                  palette.green
                  palette.cyan
                  palette.yellow
                  palette.orange
                  palette.pink
                  palette.purple
                  palette.red
                  palette.magenta
                ];
              };
              memory = {
                ram_color = roles.state.success.hex;
                swap_color = roles.state.attention.hex;
              };
              network = {
                rx_color = roles.state.success.hex;
                tx_color = roles.accent.tertiary.hex;
                rx_total_color = roles.accent.primary.hex;
                tx_total_color = roles.state.attention.hex;
              };
              battery = {
                high_battery_color = roles.state.success.hex;
                medium_battery_color = roles.state.warning.hex;
                low_battery_color = roles.state.danger.hex;
              };
            };
            processes = {
              current_usage = true;
              default_grouped = true;
              default_memory_value = true;
              columns = [
                "PID"
                "Name"
                "CPU%"
                "Mem%"
              ]
              ++ lib.optionals isDarwin [
                "GPU%"
                "GMem%"
              ]
              ++ [
                "User"
                "State"
              ];
            };
            disk = {
              columns = [
                "Disk"
                "Mount"
                "Used%"
                "Free"
                "R/s"
                "W/s"
              ];
              name_filter =
                if isDarwin then
                  { list = [ "devfs" ]; }
                else
                  {
                    list = [ "^(loop|ram|zram)[0-9]+" ];
                    regex = true;
                  };
              mount_filter = {
                list =
                  if isDarwin then
                    [
                      "^/System/Volumes/(VM|Preboot|Update|xarts|iSCPreboot|Hardware)$"
                      "^/Volumes/Recovery$"
                    ]
                  else
                    [ "^/(boot|dev|proc|run|sys|tmp)(/|$)" ];
                regex = true;
              };
            };
            network_graph = {
              use_binary_prefix = true;
              interface_filter = {
                list =
                  if isDarwin then
                    [
                      "lo0"
                      "utun.*"
                      "awdl0"
                      "llw0"
                      "anpi.*"
                      "bridge.*"
                      "ap1"
                    ]
                  else
                    [
                      "lo"
                      "docker.*"
                      "br-.*"
                      "veth.*"
                      "virbr.*"
                    ];
                regex = true;
                whole_word = true;
              };
            };
          };
        };

        # --- [ALIASES] ------------------------------------------------------------------
        zsh.shellAliases.top = "btm";
      };
    };
}
