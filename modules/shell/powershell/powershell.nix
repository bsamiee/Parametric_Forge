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
            ''HOME="$TMPDIR" ${env}${bin} ${lib.escapeShellArgs row.args}'' + "\n"
          ) inits}
          } | ${lib.getExe pkgs.perl} -0777 -pe \
            's/\n?[ \t]*try\s*\{[^{}]*prepare-search-index[^{}]*\}\s*catch\s*\{[^{}]*\}//s or die "prepare-search-index block not found\n"' \
            >"$out"
        '';
      };
    };
}
