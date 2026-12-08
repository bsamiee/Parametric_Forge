{
  flake.modules.homeManager.base =
    { lib, pkgs, ... }:
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ pkgs.procs ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile."procs/config.toml".source =
        let
          col = kind: extra: { inherit kind; } // extra;
          separator = col "Separator" { style = "White|BrightBlack"; };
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
        in
        (pkgs.formats.toml { }).generate "procs-config" {
          inherit columns;
          style = {
            unit = "Blue|Black";
            tree = "Cyan|Black";
            # by_percentage and by_state have no per-key defaults: each table lists every key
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
            # procs counts sort.column over built columns, which skip empty Slots, so Slots stay after UsageCpu
            column = lib.lists.findFirstIndex (
              c: c.kind == "UsageCpu"
            ) (throw "procs: UsageCpu column missing") columns;
            order = "Descending";
          };
          pager.detect_width = true;
        };
    };
}
