{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      cacheDir = "${config.xdg.cacheHome}/zsh";
      zshBin = lib.getExe config.programs.zsh.package;

      # --- [COMPDUMP] -------------------------------------------------------------------

      compPaths = pkgs.buildEnv {
        name = "zsh-comp-paths";
        paths = [
          (lib.lowPrio pkgs.zsh-completions)
        ]
        ++ lib.filter (
          p:
          !lib.elem (lib.getName p) [
            "nixos-version"
            "darwin-version"
          ]
        ) (config.home.packages ++ osConfig.environment.systemPackages);
        pathsToLink = [ "/share/zsh" ];
        ignoreCollisions = true;
      };
      compDump = pkgs.runCommandLocal "zsh-compdump" { } ''
        mkdir -p "$out"
        HOME=$TMPDIR ${zshBin} -f -c '
          fpath=("$2/share/zsh/site-functions" "$2/share/zsh/vendor-completions" $fpath)
          autoload -Uz compinit
          compinit -u -d "$1/zcompdump"
          zcompile -R -- "$1/zcompdump.zwc" "$1/zcompdump"
        ' _ "$out" ${lib.escapeShellArg compPaths}
      '';
      zstyles =
        lib.concatMapAttrsStringSep "\n"
          (context: lib.concatMapAttrsStringSep "\n" (key: value: "zstyle '${context}' ${key} ${value}"))
          {
            ":completion:*" = {
              completer = "_complete _ignored _approximate";
              matcher-list = "'m:{[:lower:][:upper:]}={[:upper:][:lower:]}'";
              use-cache = "true";
              cache-path = lib.escapeShellArg "${cacheDir}/zcompcache";
              menu = "no";
              group-name = "''";
              accept-exact-dirs = "true";
              special-dirs = "true";
              squeeze-slashes = "true";
              list-colors = ''"''${(@s.:.)LS_COLORS}"'';
            };
            ":completion:*:approximate:*:*:*".max-errors = "1 numeric";
            ":completion:*:descriptions".format = "'[%d]'";
            ":fzf-tab:*" = {
              use-fzf-default-opts = "yes";
              fzf-pad = "4";
              switch-group = "'<' '>'";
            };
            ":fzf-tab:complete:(cd|cdi):*".fzf-preview =
              "'[[ -d $realpath ]] && eza -1 --color=always --icons=always -- \"$realpath\"'";
            ":fzf-tab:complete:(ls|eza|bat|cat|vim|code|code-insiders):*".fzf-preview =
              "'[[ -d $realpath ]] && eza -la --color=always --icons=always -- \"$realpath\"; [[ -f $realpath ]] && bat --color=always --style=numbers --line-range=:200 -- \"$realpath\" 2>/dev/null || :'";
            ":fzf-tab:complete:kill:*".fzf-preview = "'ps -p $word -o pid,ppid,stat,command 2>/dev/null'";
            ":fzf-tab:complete:(-parameter-|-brace-parameter-|export|unset|expand):*".fzf-preview =
              "'print -r -- \${(P)word}'";
          };
    in
    {

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh = {
        setOptions = [ "COMPLETE_IN_WORD" ];
        completionInit = "";
      };

      # --- [DEFERRED_INIT] --------------------------------------------------------------

      local.zsh.deferred = {
        compinit = lib.hm.dag.entryAnywhere ''
          fpath=(${compPaths}/share/zsh/site-functions ${compPaths}/share/zsh/vendor-completions $fpath)
          autoload -Uz compinit
          compinit -C -d ${compDump}/zcompdump
        '';
        zstyle = lib.hm.dag.entryAfter [ "compinit" ] zstyles;
      };
    };
}
