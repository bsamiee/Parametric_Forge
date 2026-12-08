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

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      zoxideVars = {
        _ZO_DATA_DIR = "${config.xdg.dataHome}/zoxide";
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
                [
                  "/usr/bin"
                  "/usr/sbin"
                  "/sbin"
                  "/bin"
                ]
                ++ (
                  if pkgs.stdenv.hostPlatform.isDarwin then
                    [
                      "/private/tmp"
                      "/private/var/tmp"
                      "/private/var/folders"
                    ]
                  else
                    [
                      "/tmp"
                      "/var/tmp"
                      "/run"
                      "/proc"
                      "/sys"
                    ]
                )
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
