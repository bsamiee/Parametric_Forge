{
  config,
  host,
  lib,
  pkgs,
  ...
}: let
  dotDir = lib.removePrefix "${config.home.homeDirectory}/" config.programs.zsh.dotDir;
in {
  imports = [
    ./init.nix
    ./completions.nix
    ./plugins.nix
    ./options.nix
    ./config.nix
    ../../aliases
  ];

  programs.zsh = {
    enable = true;
    package = null;
  };

  # --- [WORDCODE]
  _module.args.zshCompiled = src:
    pkgs.runCommandLocal "zsh-compiled" {} ''
      cp -RL ${src} $out
      chmod -R u+w $out
      ${host.user.shell} -f -c 'for f in $1/**/*.zsh(N.); zcompile -- $f' _ $out
    '';
  home.file = lib.genAttrs' [".zshenv" ".zshrc" ".zprofile"] (name:
    lib.nameValuePair "${dotDir}/${name}.zwc" {
      source = pkgs.runCommandLocal "zsh${name}.zwc" {} ''
        cp ${config.home.file."${dotDir}/${name}".source} ${name}
        ${host.user.shell} -f -c 'zcompile -- $1' _ ${name}
        mv ${name}.zwc $out
      '';
    });
}
