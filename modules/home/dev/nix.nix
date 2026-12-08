{ inputs, ... }:
{
  flake.modules.homeManager.base =
    {
      config,
      lib,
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
          if [[ -t 2 && ''${TERM:-dumb} != dumb && -z ''${CI-} && -z ''${CLAUDECODE-} ]]; then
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
        ${lib.getExe config.programs.nix-search-tv.package} print >/dev/null 2>&1 || status=$?
      '';

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        pkgs.angrr
        pkgs.deadnix
        pkgs.dix
        pkgs.nix-diff
        pkgs.nix-tree
        pkgs.nix-update
        pkgs.nixd
        pkgs.nixf
        pkgs.nixfmt
        pkgs.nixpkgs-hammering
        pkgs.nurl
        pkgs.statix
      ];

      # --- [COMMA] ----------------------------------------------------------------------

      home.sessionVariables.COMMA_PICKER = lib.getExe commaPicker;
      programs.nix-index-database.comma.enable = true;

      # --- [NIX_INDEX] ------------------------------------------------------------------

      programs.nix-index = {
        package = (import inputs.nix-index-database { inherit pkgs; }).nix-index-with-small-db;
        symlinkToCacheHome = false;
      };

      # --- [NIX_INIT] -------------------------------------------------------------------

      programs.nix-init = {
        enable = true;
        settings.access-tokens."github.com".command = [
          (lib.getExe config.programs.gh.package)
          "auth"
          "token"
        ];
      };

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
        };
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      programs.zsh.initContent = lib.mkOrder zshOrder.nixYourShell ''
        source ${nixYourShellInit}/init.zsh
      '';
    };
}
