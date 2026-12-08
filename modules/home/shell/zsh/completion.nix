{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      zshOrder,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      cacheDir = "${config.xdg.cacheHome}/zsh";
    in
    {

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh = {

        # --- [COMPLETION_INIT]

        setOptions = [ "COMPLETE_IN_WORD" ];
        localVariables.ZSH_COMPDUMP =
          [ pkgs.zsh-completions ] ++ config.home.packages ++ osConfig.environment.systemPackages
          # nixos-version holds no completions and embeds the configuration revision, which changes every commit
          |> lib.filter (package: lib.getName package != "nixos-version")
          |> map toString
          |> builtins.toJSON
          |> builtins.hashString "sha256"
          |> builtins.substring 0 12
          |> (fingerprint: "${cacheDir}/zcompdump-\${ZSH_VERSION}-${fingerprint}");

        completionInit = ''
          autoload -Uz compinit
          compinit -C -d "$ZSH_COMPDUMP"
          if [[ ! -f $ZSH_COMPDUMP.zwc || $ZSH_COMPDUMP -nt $ZSH_COMPDUMP.zwc ]]; then
            {
              zcompile -- "$ZSH_COMPDUMP"
              setopt extended_glob
              rm -f -- ${lib.escapeShellArg cacheDir}/zcompdump-*~"$ZSH_COMPDUMP"*(N)
            } &!
          fi
        '';

        # --- [FPATH_AND_ZSTYLES]

        initContent =
          let
            zstyles =
              lib.concatMapAttrsStringSep "\n"
                (context: lib.concatMapAttrsStringSep "\n" (key: value: "zstyle '${context}' ${key} ${value}"))
                {
                  ":completion:*" = {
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
                  ":completion:*:descriptions".format = "'[%d]'";
                  ":fzf-tab:*" = {
                    use-fzf-default-opts = "yes";
                    fzf-pad = "4";
                    switch-group = "'<' '>'";
                  };
                  ":fzf-tab:complete:(cd|cdi):*".fzf-preview = "'eza -1 --color=always --icons=always $realpath'";
                  ":fzf-tab:complete:(ls|eza|bat|cat|vim|code):*".fzf-preview =
                    "'[[ -d $realpath ]] && eza -la --color=always --icons=always $realpath || bat --color=always --style=numbers --line-range=:200 $realpath 2>/dev/null'";
                  ":fzf-tab:complete:kill:*".fzf-preview = "'ps -p $word -o pid,ppid,stat,command 2>/dev/null'";
                  ":fzf-tab:complete:(-parameter-|-brace-parameter-|export|unset|expand):*".fzf-preview =
                    "'print -r -- \${(P)word}'";
                };
          in
          lib.mkMerge [
            (lib.mkOrder zshOrder.fpathPreinit ''
              # --- [FPATH_PREINIT]
              fpath=(${pkgs.zsh-completions}/share/zsh/site-functions $fpath)
            '')

            (lib.mkOrder zshOrder.zstyle ''
              # --- [ZSTYLE_ROWS]
              ${zstyles}
            '')
          ];
      };

      # --- [CACHE_DIR] ------------------------------------------------------------------

      xdg.cacheFile."zsh/.keep".text = "";
    };
}
