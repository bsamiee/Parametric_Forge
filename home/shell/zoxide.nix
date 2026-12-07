{
  config,
  lib,
  zshInit,
  zshOrder,
  ...
}:
let
  zoxide = lib.getExe config.programs.zoxide.package;
  zoxideEnv = lib.filterAttrs (name: _: lib.hasPrefix "_ZO_" name) config.home.sessionVariables;
  zoxideInit = zshInit "zoxide-init" zoxideEnv ''
    ${zoxide} init zsh ${lib.escapeShellArgs config.programs.zoxide.options} > $out/init.zsh
  '';
in
{
  programs.zoxide = {
    enable = true;

    options = [
      "--cmd=cd"
    ];
  };

  home.sessionVariables = {
    _ZO_DATA_DIR = "${config.xdg.dataHome}/zoxide";
    _ZO_RESOLVE_SYMLINKS = "1";
    _ZO_EXCLUDE_DIRS = "${config.home.homeDirectory}:/private/tmp:/private/tmp/*:/private/var/tmp/*:/private/var/folders/*:/usr/bin/*:/usr/sbin/*:/sbin/*:/bin/*";
  };

  # --- [ZSH_INIT]
  programs.zsh.initContent = lib.mkOrder zshOrder.zoxide ''
    source ${zoxideInit}/init.zsh
  '';
}
