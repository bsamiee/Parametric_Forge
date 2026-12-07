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
      inherit (pkgs.stdenv.hostPlatform) isDarwin system;
      inherit (config.local) host;

      # --- [COMMA] ----------------------------------------------------------------------
      commaPicker = pkgs.writeShellApplication {
        name = "comma-picker";
        text = ''
          if [[ -t 2 && -n ''${TERM-} && $TERM != dumb && -z ''${CI-} && -z ''${CLAUDECODE-} ]]; then
            exec ${lib.getExe config.programs.fzf.package} "$@"
          fi
          candidates=""
          IFS= read -r -d "" candidates || true
          printf 'comma: multiple packages match (non-interactive):\n%s' "$candidates" >&2
          exit 1
        '';
      };

      # --- [SHELL_INIT] -----------------------------------------------------------------
      # Omit --nom: nh 4.5 embeds rom for TTY/pipe auto-retirement and keeps non-TTY pipes clean.
      nixYourShellInit = zshInit "nix-your-shell-init" { } ''
        ${lib.getExe config.programs.nix-your-shell.package} --absolute ${lib.escapeShellArg host.shell} > $out/init.zsh
      '';
    in
    {
      # --- [NIX_INDEX_DATABASE] ---------------------------------------------------------
      imports = [ inputs.nix-index-database.homeModules.nix-index ];

      programs = {
        # --- [NIX_INDEX] ----------------------------------------------------------------
        nix-index = {
          package = inputs.nix-index-database.packages.${system}.nix-index-with-small-db;
          symlinkToCacheHome = false;
        };

        nix-index-database.comma.enable = true;

        # --- [NIX_INIT] -----------------------------------------------------------------
        nix-init = {
          enable = true;
          settings = {
            nixpkgs = ''builtins.getFlake "nixpkgs"'';
            access-tokens."github.com".command = [
              (lib.getExe config.programs.gh.package)
              "auth"
              "token"
            ];
          };
        };

        # --- [NIX_YOUR_SHELL] -----------------------------------------------------------
        nix-your-shell.enable = true;

        # --- [NIX_SEARCH_TV] ------------------------------------------------------------
        nix-search-tv = {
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

        # --- [ALIASES] ------------------------------------------------------------------
        zsh = {
          initContent = lib.mkOrder zshOrder.nixYourShell ''
            source ${nixYourShellInit}/init.zsh
          '';

          shellAliases = {
            ns = "nh search";
            nso = "nh search options";
            nsd = "nh search options --scope=nix-darwin";
            nsh = "nh search options --scope=home-manager";
            nsn = "nh search options --scope=nixos";
            nsi = "nh search issues";
            nspr = "nh search prs";
            nrepl = if isDarwin then "nh darwin repl" else "nh os repl";
            ndiff = "dix last";
            nparse = "nix-instantiate --parse";
          };

          siteFunctions.nw = ''
            nix-locate --at-root -w "/bin/''${1:?usage: nw <command>}" "''${@:2}"
          '';
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------
      home = {
        sessionVariables.COMMA_PICKER = lib.getExe commaPicker;

        packages = [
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
      };
    };
}
