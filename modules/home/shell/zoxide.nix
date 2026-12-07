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

      # --- [ZOXIDE] ---------------------------------------------------------------------
      zoxideBin = lib.getExe config.programs.zoxide.package;
      zoxideVars = {
        _ZO_DATA_DIR = "${config.xdg.dataHome}/zoxide";
        _ZO_RESOLVE_SYMLINKS = "1";
        _ZO_EXCLUDE_DIRS = lib.concatStringsSep ":" (
          [
            config.home.homeDirectory
            "/tmp"
            "/tmp/*"
            "/var/tmp/*"
            "/usr/bin/*"
            "/usr/sbin/*"
            "/sbin/*"
            "/bin/*"
          ]
          ++ lib.optionals isDarwin [
            "/private/tmp"
            "/private/tmp/*"
            "/private/var/tmp/*"
            "/private/var/folders/*"
          ]
          ++ lib.optionals (!isDarwin) [
            "/run/*"
            "/proc/*"
            "/sys/*"
          ]
        );
      };
      zoxideInit = zshInit "zoxide-init" zoxideVars ''
        ${zoxideBin} init zsh ${lib.escapeShellArgs config.programs.zoxide.options} > $out/init.zsh
      '';
    in
    {
      home.sessionVariables = zoxideVars;

      programs = {
        zoxide = {
          enable = true;
          options = [ "--cmd=cd" ];
        };

        zsh.initContent = lib.mkOrder zshOrder.zoxide ''
          source ${zoxideInit}/init.zsh
        '';
      };
    };
}
