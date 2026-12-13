{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgFor,
      zshInit,
      zshOrder,
      ...
    }:
    let
      # Init template reads these at generation and the binary at runtime; tmp roots cover both platforms
      zoxideVars = {
        _ZO_RESOLVE_SYMLINKS = "1";
        _ZO_EXCLUDE_DIRS =
          [
            config.home.homeDirectory
          ]
          ++
            lib.concatMap
              (path: [
                path
                "${path}/*"
              ])
              [
                "/tmp"
                "/var/tmp"
                "/private/tmp"
                "/private/var/tmp"
                "/private/var/folders"
              ]
          |> lib.concatStringsSep ":";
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

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.zoxide ''
        source ${zoxideInit}/init.zsh
      '';

      local.zsh.deferred.zoxide = lib.hm.dag.entryAfter [ "compinit" ] ''
        compdef __zoxide_z_complete cd
      '';
    };
}
