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
      inherit (config.local) host theme typography;
      inherit (theme) palette roles;
      tomlFormat = pkgs.formats.toml { };
      hasBattery = host.hasBattery or host.isDarwin;

      # --- [PROCS]
      col = kind: extra: { inherit kind; } // extra;
      separator = col "Separator" { style = "White|BrightBlack"; };
      procsConfig = {
        columns = [
          (col "Pid" {
            style = "BrightYellow|Yellow";
            numeric_search = true;
          })
          (col "Ppid" {
            style = "Yellow|Yellow";
            numeric_search = true;
          })
          (col "User" {
            style = "BrightGreen|Green";
            nonnumeric_search = true;
            min_width = 8;
          })
          separator
          (col "State" { style = "ByState"; })
          (col "UsageCpu" {
            style = "ByPercentage";
            align = "Right";
          })
          (col "UsageMem" {
            style = "ByPercentage";
            align = "Right";
          })
          (col "VmSize" { align = "Right"; })
          (col "VmRss" { align = "Right"; })
          (col "TcpPort" {
            style = "BrightCyan|Cyan";
            numeric_search = true;
            max_width = 20;
          })
          (col "UdpPort" {
            style = "BrightCyan|Cyan";
            numeric_search = true;
            max_width = 20;
          })
          (col "ReadBytes" { align = "Right"; })
          (col "WriteBytes" { align = "Right"; })
          separator
          (col "Slot" { style = "BrightWhite|Black"; })
          (col "CpuTime" { style = "BrightCyan|Cyan"; })
          (col "StartTime" { style = "BrightMagenta|Magenta"; })
          (col "ElapsedTime" { style = "Magenta|Magenta"; })
          (col "Command" {
            style = "BrightWhite|Black";
            nonnumeric_search = true;
          })
        ];
        style = {
          unit = "Blue|Black";
          tree = "Cyan|Black";
          # procs strictly requires every by_percentage and by_state key via Serde.
          by_percentage = {
            color_000 = "BrightGreen|Green";
            color_025 = "Green|Green";
            color_050 = "BrightYellow|Yellow";
            color_075 = "Yellow|Yellow";
            color_100 = "BrightRed|Red";
          };
          by_state = {
            color_d = "Blue|Blue";
            color_r = "BrightGreen|Green";
            color_s = "BrightCyan|Cyan";
            color_t = "BrightYellow|Yellow";
            color_z = "BrightRed|Red";
            color_x = "BrightMagenta|Magenta";
            color_k = "Yellow|Yellow";
            color_w = "BrightBlue|Blue";
            color_p = "BrightYellow|Yellow";
          };
        };
        display.show_footer = true;
        sort = {
          column = 5;
          order = "Descending";
        };
        pager.detect_width = true;
      };

      # --- [FASTFETCH_MODULES]
      ff =
        type: key: extra:
        { inherit type key; } // extra;
      brk = {
        type = "break";
      };
      packagesModule =
        if isDarwin then
          ff "packages" " └ 󰏖  " {
            disabled = [
              "nix"
              "macports"
              "pkgsrc"
              "cargo"
              "pip"
              "npm"
              "conda"
              "vcpkg"
            ];
            format = "{brew} (brew), {brew-cask} (cask)";
          }
        else
          ff "packages" " └ 󰏖  " {
            disabled = [
              "brew"
              "cargo"
              "pip"
              "npm"
              "conda"
              "vcpkg"
            ];
          };
      uiModules =
        if host.hasGui then
          [
            (ff "wm" "UI   " { format = "{pretty-name}"; })
            (ff "wmtheme" " ├ 󰉼  " { })
            (ff "shell" " ├   " { format = "{pretty-name} {version}"; })
            (ff "terminal" " ├ 󰕰  " { format = "{pretty-name}"; })
            (ff "custom" " └   " { format = typography.projections.fastfetchLabel; })
          ]
        else
          [
            (ff "shell" "UI   " { format = "{pretty-name} {version}"; })
            (ff "terminal" " └ 󰕰  " { format = "{pretty-name}"; })
          ];
      hwModules = [
        (ff "cpu" "HW   " { format = "{name} ({cores-physical}) @ {freq-max}"; })
        (ff "memory" " ├   " { format = "{used} / {total}"; })
        (ff "swap" " ├ 󰓡  " { format = "{used} / {total} ({percentage})"; })
        (ff "disk" (if host.hasGui || hasBattery then " ├ 󰋊  " else " └ 󰋊  ") {
          folders = "/";
          format = "{size-used} / {size-total} ({size-percentage})";
        })
      ]
      ++ lib.optionals host.hasGui [
        (ff "display" " ├ 󰍹  " { format = "{width}x{height} @ {refresh-rate}Hz"; })
        (ff "gpu" (if hasBattery then " ├ 󰍛  " else " └ 󰍛  ") { format = "{name} ({core-count})"; })
      ]
      ++ lib.optional hasBattery (ff "battery" " └ 󰁹  " { format = "{capacity} ({status})"; });
      netModules = lib.optional isDarwin (ff "wifi" "NET  " { format = "{protocol} · {band} GHz"; }) ++ [
        (ff "localip" (if isDarwin then " └   " else "NET  ") {
          format = "{ipv4}";
          compact = true;
        })
      ];
    in
    {
      programs = {
        zsh.shellAliases = {
          ff = "fastfetch";
          top = "btm";
        };

        # --- [BOTTOM]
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

        # --- [FASTFETCH]
        fastfetch = {
          enable = true;
          package = pkgs.fastfetch-unwrapped;
          settings = {
            display = {
              size.ndigits = 1;
              separator = " ";
              key.width = 6;
              percent = {
                type = [
                  "num"
                  "bar"
                ];
                color = {
                  green = roles.state.success.hex;
                  yellow = roles.state.warning.hex;
                  red = roles.state.danger.hex;
                };
              };
              color = {
                keys = roles.accent.primary.hex;
                title = roles.accent.tertiary.hex;
                separator = roles.text.muted.hex;
                output = roles.text.primary.hex;
              };
            };
            logo = {
              type = "file";
              source = "${./fastfetch-logo.txt}";
              padding = {
                top = 1;
                right = 3;
              };
            };
            modules = [
              brk
              {
                type = "title";
                format = "{user-name-colored}";
                color.user = roles.state.success.hex;
              }
              brk
              (ff "os" "OS   " { format = "{name} {version} {arch}"; })
              (ff "host" " ├ 󰇅  " { format = "{name}"; })
              (ff "kernel" " ├   " { format = "{sysname} {release}"; })
              (ff "uptime" " ├   " { })
              packagesModule
              brk
            ]
            ++ uiModules
            ++ [ brk ]
            ++ hwModules
            ++ [ brk ]
            ++ netModules
            ++ [
              brk
              {
                type = "colors";
                symbol = "circle";
                paddingLeft = 8;
              }
            ];
          };
        };
      };

      home.packages = [ pkgs.procs ] ++ lib.optional isDarwin (pkgFor "macmon");
      xdg.configFile."procs/config.toml".source = tomlFormat.generate "procs-config" procsConfig;
    };
}
