{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      zoxideVars = {
        _ZO_RESOLVE_SYMLINKS = "1";
        _ZO_EXCLUDE_DIRS = lib.concatStringsSep ":" (
          [ config.home.homeDirectory ]
          ++
            lib.concatMap
              (path: [
                path
                "${path}/*"
              ])
              (
                if isDarwin then
                  [
                    "/private/tmp"
                    "/private/var/tmp"
                    "/private/var/folders"
                  ]
                else
                  [
                    "/tmp"
                    "/var/tmp"
                  ]
              )
        );
      };
      zoxideInit = zshInit "zoxide-init" zoxideVars ''
        ${lib.getExe config.programs.zoxide.package} init zsh ${lib.escapeShellArgs config.programs.zoxide.options} > $out/init.zsh
      '';
    in
    {

      # --- [ZOXIDE] ---------------------------------------------------------------------

      home.sessionVariables = zoxideVars;

      programs.zoxide = {
        enable = true;
        package = pkgFor "zoxide";
        options = [ "--cmd=cd" ];
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.migrateZoxide = lib.mkIf isDarwin (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          # Old managed generations used XDG for db.zo as well as db.txt.
          zoxideDir=${lib.escapeShellArg "${config.xdg.dataHome}/zoxide"}
          if [[ -f "$zoxideDir/db.zo" && ! -e "$zoxideDir/db.txt" ]]; then
            run env _ZO_DATA_DIR="$zoxideDir" ${lib.getExe config.programs.zoxide.package} query --list >/dev/null
          fi
        ''
      );

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.zoxide ''
        source ${zoxideInit}/init.zsh
      '';

      local.zsh.deferred.zoxide = lib.hm.dag.entryAfter [ "compinit" ] ''
        compdef __zoxide_z_complete cd
      '';
    };
}
