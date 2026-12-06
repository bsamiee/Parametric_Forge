{
  config,
  lib,
  pkgs,
  theme,
  zshCompiled,
  ...
}:
let
  inherit (theme) palette;

  completionPackages = [
    pkgs.zsh-completions
  ];
  siteFunctions = map (p: "${p}/share/zsh/site-functions") completionPackages ++ [
    "/opt/homebrew/share/zsh/site-functions"
  ];

  fingerprint = builtins.substring 0 12 (
    builtins.hashString "sha256" (
      builtins.toJSON (map toString (completionPackages ++ config.home.packages))
    )
  );

  cacheDir = "${config.xdg.cacheHome}/zsh";

  tc = c: "38;2;${toString c.r};${toString c.g};${toString c.b}";
  listColors = lib.concatStringsSep ":" [
    "di=1;${tc palette.cyan}"
    "ln=${tc palette.magenta}"
    "or=${tc palette.red}"
    "mi=${tc palette.red}"
    "ex=${tc palette.green}"
    "so=${tc palette.yellow}"
    "pi=${tc palette.yellow}"
    "bd=${tc palette.yellow}"
    "cd=${tc palette.yellow}"
    "su=${tc palette.orange}"
    "sg=${tc palette.orange}"
    "tw=${tc palette.orange}"
    "ow=${tc palette.orange}"
    "st=${tc palette.orange}"
  ];

  styles = {
    ":completion:*" = {
      matcher-list = "'m:{[:lower:][:upper:]}={[:upper:][:lower:]}'";
      use-cache = "true";
      cache-path = "\"$XDG_CACHE_HOME/zsh/zcompcache\"";
      menu = "no";
      group-name = "''";
      accept-exact-dirs = "true";
      special-dirs = "true";
      squeeze-slashes = "true";
      list-colors = "'${listColors}'";
    };
    ":completion:*:descriptions".format = "'[%d]'";
    ":fzf-tab:*" = {
      use-fzf-default-opts = "yes";
      fzf-pad = "4";
      switch-group = "'<' '>'";
    };
    ":fzf-tab:complete:(cd|__zoxide_z):*".fzf-preview =
      "'eza -1 --color=always --icons=always $realpath'";
    ":fzf-tab:complete:(ls|eza|bat|cat|vim|code):*".fzf-preview =
      "'[[ -d $realpath ]] && eza -la --color=always --icons=always $realpath || bat --color=always --style=numbers --line-range=:200 $realpath 2>/dev/null'";
    ":fzf-tab:complete:kill:*".fzf-preview = "'ps -p $word -o pid,ppid,stat,command 2>/dev/null'";
    ":fzf-tab:complete:(-parameter-|-brace-parameter-|export|unset|expand):*".fzf-preview =
      "'echo \${(P)word}'";
  };

  zstyleLines =
    styles
    |> lib.mapAttrsToList (
      context: entries: lib.mapAttrsToList (key: value: "zstyle '${context}' ${key} ${value}") entries
    )
    |> lib.flatten
    |> lib.concatStringsSep "\n";
in
{
  programs.zsh = {
    completionInit = ''
      autoload -U compinit
      compinit -C -d "$ZSH_COMPDUMP"
      if [[ ! -f $ZSH_COMPDUMP.zwc || $ZSH_COMPDUMP -nt $ZSH_COMPDUMP.zwc ]]; then
        {
          setopt extended_glob
          zcompile "$ZSH_COMPDUMP"
          rm -f -- ${cacheDir}/zcompdump-*~$ZSH_COMPDUMP*(N)
        } &!
      fi
    '';

    initContent = lib.mkMerge [
      (lib.mkOrder 400 ''
        # --- [FPATH_PREINIT]
        typeset -g ZSH_COMPDUMP="${cacheDir}/zcompdump-''${ZSH_VERSION}-${fingerprint}"
        fpath=(${lib.concatMapStringsSep " " (d: "\"${d}\"") siteFunctions} $fpath)
      '')

      (lib.mkOrder 550 ''
        # --- [ZSTYLE_ROWS]
        ${zstyleLines}
      '')

      (lib.mkOrder 580 ''
        # --- [FZF_TAB_SOURCE]
        source ${zshCompiled pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh
      '')
    ];
  };
}
