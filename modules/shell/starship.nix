{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      zshInit,
      zshOrder,
      zshTermGuard,
      ...
    }:
    let
      inherit (config.local) theme;
      inherit (theme) roles;
      pointer = "❯";
      mark = "%F{\${\${\${\${STARSHIP_CMD_STATUS:-0}:#0}:+${colors.danger}}:-${colors.success}}}${pointer}";
      colors = theme.hexOf {
        inherit (roles.text) muted;
        inherit (roles.state) success danger;
        accent = roles.accent.primary;
      };

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      starship = lib.getExe config.programs.starship.package;
      starshipInit =
        zshInit "starship-init"
          {
            STARSHIP_CONFIG = config.home.file.${config.programs.starship.configPath}.source;
            STARSHIP_SHELL = "zsh";
          }
          ''
            export STARSHIP_CACHE=$TMPDIR
            ${starship} init zsh > $out/init.zsh
            substituteInPlace $out/init.zsh --replace-fail \
              'PROMPT2="$(${starship} prompt --continuation)"' \
              "PROMPT2=$(printf %q "$(${starship} prompt --continuation)")"
          '';
    in
    {

      # --- [STARSHIP] -------------------------------------------------------------------

      home.sessionVariables.STARSHIP_LOG = "error";

      programs.starship = {
        enable = true;
        settings = theme.render ./starship.toml;
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.starship ''
        if ${zshTermGuard}; then
          zmodload -F zsh/system p:sysparams 2>/dev/null || :
          source ${starshipInit}/init.zsh
          PROMPT='${"$"}{_starship_prompt}'
          RPROMPT=
          typeset -gi _starship_fd=0 _starship_pid=0
          typeset -g _starship_prompt=
          _starship_async_cancel() {
            (( ! _starship_fd )) || {
              zle -F "$_starship_fd"
              exec {_starship_fd}<&-
              _starship_fd=0
            }
            (( _starship_pid <= 1 || _starship_pid == $$ )) ||
              kill -- -"$_starship_pid" 2>/dev/null || {
                pkill -P "$_starship_pid" 2>/dev/null || :
                kill "$_starship_pid" 2>/dev/null || :
              }
            _starship_pid=0
          }
          _starship_async_cb() {
            local output
            (( _starship_fd == $1 )) || return 0
            IFS= read -r -d "" -u "$1" output
            _starship_pid=0
            _starship_async_cancel
            [[ -n $output ]] && _starship_prompt=$output && zle && zle .reset-prompt
          }
          _starship_async_render() {
            _starship_async_cancel
            _starship_prompt="%F{${colors.accent}}%~%f"$'\n'"%B${mark}%f%b "
            exec {_starship_fd}< <(
              print -r -- ''${sysparams[pid]:-0}
              exec ${starship} prompt \
                --terminal-width="$COLUMNS" --keymap="''${KEYMAP:-}" \
                --status="''${STARSHIP_CMD_STATUS:-}" --pipestatus="''${STARSHIP_PIPE_STATUS[*]:-}" \
                --cmd-duration="''${STARSHIP_DURATION:-}" --jobs="$STARSHIP_JOBS_COUNT" 2>/dev/null
            ) || return 0
            IFS= read -r -u "$_starship_fd" _starship_pid || _starship_pid=0
            zle -F "$_starship_fd" _starship_async_cb || _starship_async_cancel
          }
          _transient-prompt-apply() {
            zle || return 0
            local _starship_prompt="%F{${colors.muted}}%D{%H:%M}%f %B${mark}%f%b "
            zle .reset-prompt
          }
          TRAPINT() { _transient-prompt-apply; return $(( 128 + $1 )) }
          add-zsh-hook precmd _starship_async_render
          add-zsh-hook preexec _starship_async_cancel
          autoload -Uz add-zle-hook-widget
          add-zle-hook-widget zle-line-finish _starship_async_cancel
          add-zle-hook-widget zle-line-finish _transient-prompt-apply
        fi
      '';
    };
}
