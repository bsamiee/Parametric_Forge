{
  config,
  lib,
  pkgs,
  zshCompiled,
  ...
}:
let
  zoxide = lib.getExe config.programs.zoxide.package;
  zoxideEnv = lib.filterAttrs (name: _: lib.hasPrefix "_ZO_" name) config.home.sessionVariables;
in
{
  programs.zoxide = {
    enable = true;
    enableZshIntegration = false;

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
  programs.zsh.initContent = lib.mkOrder 851 ''
    source ${
      zshCompiled (
        pkgs.runCommand "zoxide-init" zoxideEnv
          "mkdir $out && ${zoxide} init zsh ${lib.escapeShellArgs config.programs.zoxide.options} > $out/init.zsh"
      )
    }/init.zsh
  '';
}
