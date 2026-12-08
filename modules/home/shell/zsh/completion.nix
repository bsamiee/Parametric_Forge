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

      # --- [FINGERPRINT] ----------------------------------------------------------------

      fingerprint =
        [ pkgs.zsh-completions ] ++ config.home.packages ++ osConfig.environment.systemPackages
        # nixos-version holds no completions and embeds the configuration revision, which changes every commit
        |> lib.filter (package: lib.getName package != "nixos-version")
        |> map toString
        |> builtins.toJSON
        |> builtins.hashString "sha256"
        |> builtins.substring 0 12;
    in
    {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.zsh-completion-cache.text = ''
        if [[ -f ${lib.escapeShellArg "${cacheDir}/compdump-fingerprint"} ]] && read -r compdump_fingerprint < ${lib.escapeShellArg "${cacheDir}/compdump-fingerprint"}; then
          find ${lib.escapeShellArg cacheDir} -maxdepth 1 -type f -name 'zcompdump-*' \
            ! -name "zcompdump-*-$compdump_fingerprint" \
            ! -name "zcompdump-*-$compdump_fingerprint.zwc" \
            -mtime +14 -delete || status=$?
        fi
      '';

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh = {

        # --- [COMPLETION_INIT]

        setOptions = [ "COMPLETE_IN_WORD" ];
        localVariables.ZSH_COMPDUMP = "${cacheDir}/zcompdump-\${ZSH_VERSION}-${fingerprint}";

        completionInit = ''
          autoload -Uz compinit
          compinit -C -d "$ZSH_COMPDUMP"
          if [[ -f $ZSH_COMPDUMP && ( ! -f $ZSH_COMPDUMP.zwc || $ZSH_COMPDUMP -nt $ZSH_COMPDUMP.zwc ) ]]; then
            {
              tmp="$ZSH_COMPDUMP.$$.zwc"
              zcompile -- "$tmp" "$ZSH_COMPDUMP" && command mv -f -- "$tmp" "$ZSH_COMPDUMP.zwc"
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
                    "'if [[ -d $realpath ]]; then eza -la --color=always --icons=always -- \"$realpath\"; elif [[ -f $realpath ]]; then bat --color=always --style=numbers --line-range=:200 -- \"$realpath\" 2>/dev/null; fi'";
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

      # Read from the activated file during maintenance to avoid a package fingerprint cycle.
      xdg.cacheFile."zsh/compdump-fingerprint".text = "${fingerprint}\n";
    };
}
