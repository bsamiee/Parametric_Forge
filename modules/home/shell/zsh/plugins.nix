{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      zshCompiled,
      zshOrder,
      ...
    }:
    let
      inherit (config.local.theme) roles;
      inherit (roles) syntax;

      # --- [HIGHLIGHT_STYLES] -----------------------------------------------------------

      fg = c: "fg=${c.hex}";
    in
    {
      programs.zsh = lib.mkMerge [
        {

          # --- [SYNTAX_HIGHLIGHTING] ----------------------------------------------------

          syntaxHighlighting = {
            enable = true;
            package = zshCompiled pkgs.zsh-syntax-highlighting;
            styles =
              [
                (lib.genAttrs [
                  "alias"
                  "arg0"
                  "builtin"
                  "command"
                  "function"
                  "global-alias"
                  "hashed-command"
                  "suffix-alias"
                ] (_: fg syntax.function))
                (lib.genAttrs [
                  "back-quoted-argument-delimiter"
                  "command-substitution-delimiter"
                  "commandseparator"
                  "double-hyphen-option"
                  "process-substitution-delimiter"
                  "redirection"
                  "single-hyphen-option"
                ] (_: fg syntax.operator))
                (lib.genAttrs [
                  "assign"
                  "back-dollar-quoted-argument"
                  "back-double-quoted-argument"
                  "dollar-double-quoted-argument"
                ] (_: fg syntax.variable))
                (lib.genAttrs [
                  "dollar-quoted-argument"
                  "double-quoted-argument"
                  "single-quoted-argument"
                ] (_: fg syntax.string))
                (lib.genAttrs [
                  "globbing"
                  "history-expansion"
                ] (_: fg syntax.constant))
                {
                  unknown-token = "${fg syntax.invalid},bold";
                  reserved-word = fg syntax.keyword;
                  precommand = "${fg syntax.function},underline";
                  autodirectory = "${fg roles.accent.primary},underline";
                  path = "${fg roles.text.primary},underline";
                  comment = fg syntax.comment;
                }
              ]
              |> lib.mergeAttrsList;
          };
        }
        {

          # --- [AUTOSUGGESTIONS] --------------------------------------------------------

          localVariables = {
            ZSH_AUTOSUGGEST_BUFFER_MAX_SIZE = 20;
            ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE = fg roles.text.muted;
            ZSH_AUTOSUGGEST_MANUAL_REBIND = 1;
          };

          initContent = lib.mkOrder zshOrder.autosuggestions ''
            source ${zshCompiled pkgs.zsh-autosuggestions}/share/zsh-autosuggestions/zsh-autosuggestions.zsh
            unset ZSH_AUTOSUGGEST_USE_ASYNC
          '';
        }
        {

          # --- [FZF_TAB] ----------------------------------------------------------------

          initContent = lib.mkOrder zshOrder.fzfTab ''
            # --- [FZF_TAB_SOURCE]
            source ${zshCompiled pkgs.zsh-fzf-tab}/share/fzf-tab/fzf-tab.plugin.zsh
          '';
        }
      ];
    };
}
