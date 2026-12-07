{
  flake.modules.homeManager.base =
    { pkgs, ... }:
    let
      tomlFormat = pkgs.formats.toml { };

      # --- [CONFIG] ---------------------------------------------------------------------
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
    in
    {
      home.packages = [ pkgs.procs ];
      xdg.configFile."procs/config.toml".source = tomlFormat.generate "procs-config" procsConfig;
    };
}
