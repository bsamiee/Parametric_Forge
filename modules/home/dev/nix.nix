{ inputs, ... }:
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
      options,
      pkgs,
      zshInit,
      zshOrder,
      ...
    }:
    let

      # --- [COMMA_PICKER] ---------------------------------------------------------------

      commaPicker = pkgs.writeShellApplication {
        name = "comma-picker";
        text = ''
          if [[ -t 2 && ''${TERM:-dumb} != dumb && ! -v CI && ! -v CLAUDECODE ]]; then
            exec ${lib.getExe config.programs.fzf.package} "$@"
          fi
          printf 'comma: multiple packages match (non-interactive):\n%s\n' "$(</dev/stdin)" >&2
          exit 1
        '';
      };

      # --- [ZSH_INIT_SCRIPT] ------------------------------------------------------------

      nixYourShellInit = zshInit "nix-your-shell-init" { } ''
        ${lib.getExe config.programs.nix-your-shell.package} --absolute ${lib.escapeShellArg config.local.host.shell} > $out/init.zsh
      '';
    in
    {
      imports = [ inputs.nix-index-database.homeModules.nix-index ];

      # --- [DEFINITIONS] ----------------------------------------------------------------

      local.maintenance.tasks.nix-search-tv.text = ''
        ${lib.getExe config.programs.nix-search-tv.package} print | ${lib.getExe pkgs.gawk} '
          /^[^/]+\/ indexing failed: / { print > "/dev/stderr"; failed = 1; next }
          !/^[^/]+\/ / { print > "/dev/stderr" }
          END { exit failed }
        ' || status=$?
      '';

      # --- [COMMA] ----------------------------------------------------------------------

      home.sessionVariables.COMMA_PICKER = lib.getExe commaPicker;
      programs.nix-index-database.comma.enable = true;

      # --- [NIX_INDEX] ------------------------------------------------------------------

      programs.nix-index.symlinkToCacheHome = false;

      # --- [NIX_YOUR_SHELL] -------------------------------------------------------------

      programs.nix-your-shell.enable = true;

      # --- [NIX_SEARCH_TV] --------------------------------------------------------------

      programs.nix-search-tv = {
        enable = true;
        settings = {
          indexes = [
            "nixpkgs"
            "home-manager"
            "nixos"
            "darwin"
            "noogle"
          ];
          enable_waiting_message = false;
          experimental.options_file.local-home = "${pkgs.writeText "local-home-options.json" (
            (pkgs.nixosOptionsDoc {
              options = { inherit (options) local; };
              transformOptions =
                option:
                let
                  # Home Manager evaluates under the prefix of its host or test node, which documented names drop
                  loc = lib.drop (lib.length options.home.username.loc - 2) option.loc;
                in
                option
                // {
                  inherit loc;
                  name = lib.showOption loc;
                };
            }).optionsNix
            |> builtins.toJSON
            |> builtins.unsafeDiscardStringContext
          )}";
        };
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.nixYourShell ''
        source ${nixYourShellInit}/init.zsh
      '';
    };
}
