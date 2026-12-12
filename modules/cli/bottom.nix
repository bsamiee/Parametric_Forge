{
  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.bottom =
    {
      formatFile,
      lib,
      pkgFor,
      pkgs,
      theme,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      inherit (theme) palette roles;
      fg = c: { color = c.hex; };
      hexList = map (c: c.hex);
      platform =
        if isDarwin then
          {
            flags.battery = true;
            disk = {
              name_filter.list = [ "devfs" ];
              mount_filter.list = [
                "^/System/Volumes/(VM|Preboot|Update|xarts|iSCPreboot|Hardware)$"
                "^/Volumes/Recovery$"
              ];
            };
            network_graph.interface_filter.list = [
              "lo0"
              "utun.*"
              "awdl0"
              "llw0"
              "anpi.*"
              "bridge.*"
              "ap1"
            ];
            styles.memory.gpu_colors = hexList [
              palette.blue
              palette.purple
              palette.cyan
              palette.magenta
              palette.yellow
              palette.pink
            ];
          }
        else
          {
            disk = {
              name_filter = {
                list = [ "^(loop|ram|zram)[0-9]+" ];
                regex = true;
              };
              mount_filter.list = [ "^/(boot|dev|proc|run|sys|tmp)(/|$)" ];
            };
            memory_graph = {
              cache_memory = true;
              zram = true;
            };
            network_graph.interface_filter.list = [
              "lo"
              "docker.*"
              "br-.*"
              "veth.*"
              "virbr.*"
            ];
            styles.memory = theme.hexOf {
              cache_color = roles.state.info;
              zram_color = palette.yellow;
            };
          };
      settings = lib.recursiveUpdate {
        flags = {
          rate = 2000;
          table_gap = "none";
          show_table_scroll_position = true;
          retention = "5m";
        };
        styles = {
          widgets =
            theme.hexOf {
              border_color = roles.focus.inactive;
              selected_border_color = roles.focus.active;
            }
            // {
              widget_title = fg roles.accent.primary;
              text = fg roles.text.primary;
              selected_text = theme.hexOf {
                color = roles.text.inverse;
                bg_color = roles.focus.active;
              };
              disabled_text = fg roles.text.muted;
            };
          tables.headers = fg roles.accent.primary // {
            bold = true;
          };
          graphs =
            theme.hexOf {
              graph_color = roles.surface.selected;
            }
            // {
              legend_text = fg roles.accent.primary;
            };
          cpu =
            theme.hexOf {
              all_entry_color = roles.accent.primary;
              avg_entry_color = roles.accent.tertiary;
            }
            // {
              cpu_core_colors = hexList [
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
          memory = theme.hexOf {
            ram_color = roles.state.success;
            swap_color = roles.state.attention;
          };
          network = theme.hexOf {
            rx_color = roles.state.success;
            tx_color = roles.accent.tertiary;
            rx_total_color = roles.accent.primary;
            tx_total_color = roles.state.attention;
          };
          battery = theme.hexOf {
            high_battery_color = roles.state.success;
            medium_battery_color = roles.state.warning;
            low_battery_color = roles.state.danger;
          };
        };
        processes = {
          current_usage = true;
          default_grouped = true;
          default_memory_value = true;
          sort_mode = "Natural";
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
            "Threads"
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
          mount_filter.regex = true;
          sort_mode = "Natural";
          use_binary_prefix = true;
        };
        temperature.sort_mode = "Natural";
        network_graph = {
          use_binary_prefix = true;
          interface_filter = {
            regex = true;
            whole_word = true;
          };
        };
      } platform;
    in
    {
      package = lib.mkDefault (pkgFor "bottom");
      env.XDG_CONFIG_HOME = pkgs.linkFarm "bottom-config" {
        "bottom/bottom.toml" = formatFile "toml" pkgs "bottom.toml" settings;
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    { pkgs, ... }:
    {

      # --- [PACKAGES]

      home.packages = [ pkgs.wrapped.bottom ];
    };
}
