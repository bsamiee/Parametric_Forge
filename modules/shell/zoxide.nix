{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      # Linux already resolves $XDG_DATA_HOME/zoxide, macOS defaults to ~/Library/Application Support
      zoxideVars = lib.optionalAttrs isDarwin { _ZO_DATA_DIR = "${config.xdg.dataHome}/zoxide"; } // {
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
        options = [ "--cmd=cd" ];
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.zoxide ''
        source ${zoxideInit}/init.zsh
      '';
    };
}
