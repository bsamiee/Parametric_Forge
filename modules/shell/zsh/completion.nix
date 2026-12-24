{
  flake.modules.homeManager.base =
    {
      chords,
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
      zshBin = lib.getExe config.programs.zsh.package;

      # --- [COMPDUMP] -------------------------------------------------------------------

      completionRoots = [
        "/share/zsh/site-functions"
        "/share/zsh/vendor-completions"
      ];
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
        pathsToLink = completionRoots;
        ignoreCollisions = true;
      };
      completionFpath = ''
        typeset -gU fpath
        fpath=(${lib.escapeShellArgs (map (root: "${compPaths}${root}") completionRoots)} "''${fpath[@]}")
      '';
      compDump = pkgs.runCommandLocal "zsh-compdump" { } ''
        mkdir -p "$out"
        HOME=$TMPDIR ${zshBin} -f -c ${lib.escapeShellArg ''
          ${completionFpath}
          autoload -Uz compinit
          compinit -u -d "$1/zcompdump"
          zcompile -R -- "$1/zcompdump.zwc" "$1/zcompdump"
          print -r -- "''${(j:,:)''${(@)''${(@ok)_comps:#*,*}:#-*}}" > "$1/commands"
        ''} _ "$out"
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
            ":fzf-tab:complete:(ls|eza|bat|cat|vim|${chords.editorCli}):*".fzf-preview =
              "'[[ -d $realpath ]] && eza -la --color=always --icons=always -- \"$realpath\"; [[ -f $realpath ]] && bat --color=always --style=numbers --line-range=:200 -- \"$realpath\" 2>/dev/null || :'";
            ":fzf-tab:complete:kill:*".fzf-preview = "'ps -p $word -o pid,ppid,stat,command 2>/dev/null'";
            ":fzf-tab:complete:(-parameter-|-brace-parameter-|export|unset|expand):*".fzf-preview =
              "'print -r -- \${(P)word}'";
          };
    in
    {

      # --- [MODULE_ARGUMENTS] -----------------------------------------------------------

      _module.args.zshCompCommands = "${compDump}/commands";

      # --- [ZSH] ------------------------------------------------------------------------

      programs.zsh = {
        setOptions = [ "COMPLETE_IN_WORD" ];
        completionInit = "";
        initContent = lib.mkOrder zshOrder.fpathPreinit completionFpath;
      };

      # --- [DEFERRED_INIT] --------------------------------------------------------------

      local.zsh.deferred = {
        compinit = lib.hm.dag.entryAnywhere ''
          autoload -Uz compinit
          compinit -C -d ${compDump}/zcompdump
        '';
        zstyle = lib.hm.dag.entryAfter [ "compinit" ] zstyles;
      };
    };
}
