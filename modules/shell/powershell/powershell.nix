{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inits = lib.importJSON ./inits.json;
    in
    {

      # --- [SESSION_VARIABLES] ----------------------------------------------------------

      home.sessionVariables.POWERSHELL_UPDATECHECK = "Off";

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      xdg.configFile = {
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
