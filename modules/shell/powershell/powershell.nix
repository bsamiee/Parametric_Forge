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
      init =
        name: command:
        pkgs.runCommandLocal "${name}.ps1" { }
          ''HOME="$TMPDIR" ${lib.getExe config.programs.${name}.package} ${command} > $out'';
    in
    {

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [ (pkgFor "powershell") ];

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      # Inits generate at build, so a shell skips a process spawn for each
      xdg.configFile = {
        "powershell/profile.ps1".source = ./profile.ps1;
        "powershell/starship.ps1".source = init "starship" "init powershell --print-full-init";
        "powershell/atuin.ps1".source = init "atuin" "init powershell";
      };
    };
}
