{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local.powershell) inits;
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.powershell.inits = lib.mkOption {
        type = lib.types.listOf (
          lib.types.submodule {
            options = {
              program = lib.mkOption { type = lib.types.str; };
              args = lib.mkOption { type = lib.types.listOf lib.types.str; };
              omit = lib.mkOption {
                type = lib.types.listOf lib.types.str;
                default = [ ];
                description = "Regular expressions, read alike by Perl and .NET, matching blocks of the program's output that the profile leaves out.";
              };
            };
          }
        );
        description = "Init commands in profile load order, rendered into one init.ps1 beside the profile.";
      };

      # --- [DEFINITIONS] ----------------------------------------------------------------

      config.local.powershell.inits = [
        {
          program = "starship";
          args = [
            "init"
            "powershell"
            "--print-full-init"
          ];
        }
        {
          program = "atuin";
          args = [
            "init"
            "powershell"
          ];
          omit = [ ''\s*try\s*\{[^{}]*prepare-search-index[^{}]*\}\s*catch\s*\{[^{}]*\}'' ];
        }
      ];

      # --- [PACKAGES] -------------------------------------------------------------------

      config.home.packages = [ pkgs.local.powershell ];
      config.home.sessionVariables.POWERSHELL_UPDATECHECK = "Off";

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      config.xdg.configFile = {
        "powershell/profile.ps1".source = ./profile.ps1;
        "powershell/init.ps1".source = pkgs.runCommandLocal "init.ps1" { } ''
          {
          ${lib.concatMapStrings (
            row:
            let
              pkg = config.programs.${row.program}.package;
              bin = lib.getExe (pkg.configuration.package or pkg);
              env = lib.optionalString (
                pkg ? ATUIN_CONFIG_DIR
              ) "ATUIN_CONFIG_DIR=${lib.escapeShellArg pkg.ATUIN_CONFIG_DIR} ";
            in
            ''HOME="$TMPDIR" ${env}${bin} ${lib.escapeShellArgs row.args}''
            + lib.concatMapStrings (
              pattern:
              " | ${lib.getExe pkgs.perl} -0777 -pe ${lib.escapeShellArg "s/${pattern}//g or die \"${row.program} init lacks a block it omits\\n\""}"
            ) row.omit
            + "\n"
          ) inits}
          } >"$out"
        '';
      };
    };
}
