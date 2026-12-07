{
  config,
  lib,
  osConfig,
  pkgs,
  zshCompiled,
  zshOrder,
  ...
}:
let
  inherit (config.local.theme) palette;

  completionPackages = [
    pkgs.zsh-completions
  ];
  siteFunctions = map (p: "${p}/share/zsh/site-functions") completionPackages ++ [
    "/opt/homebrew/share/zsh/site-functions"
  ];

  fingerprint =
    completionPackages ++ config.home.packages ++ osConfig.environment.systemPackages
    |> map toString
    |> builtins.toJSON
    |> builtins.hashString "sha256"
    |> builtins.substring 0 12;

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
      cache-path = lib.escapeShellArg "${cacheDir}/zcompcache";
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
      "'print -r -- \${(P)word}'";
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
      autoload -Uz compinit
      [[ -d ${lib.escapeShellArg cacheDir} ]] || mkdir -p -- ${lib.escapeShellArg cacheDir}
      compinit -C -d "$ZSH_COMPDUMP"
      if [[ ! -f $ZSH_COMPDUMP.zwc || $ZSH_COMPDUMP -nt $ZSH_COMPDUMP.zwc ]]; then
        {
          setopt extended_glob
          zcompile -- "$ZSH_COMPDUMP"
          old=(${lib.escapeShellArg cacheDir}/zcompdump-*~"$ZSH_COMPDUMP"*(N))
          (( $#old )) && rm -f -- $old
        } &!
      fi
    '';

    initContent = lib.mkMerge [
      (lib.mkOrder zshOrder.fpathPreinit ''
        # --- [FPATH_PREINIT]
        typeset -g ZSH_COMPDUMP="${cacheDir}/zcompdump-''${ZSH_VERSION}-${fingerprint}"
        fpath=(${lib.escapeShellArgs siteFunctions} $fpath)
      '')

      (lib.mkOrder zshOrder.zstyle ''
        # --- [ZSTYLE_ROWS]
        ${zstyleLines}
      '')

      (lib.mkOrder zshOrder.fzfTab ''
        # --- [FZF_TAB_SOURCE]
        source ${zshCompiled pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh
      '')
    ];
  };
}
