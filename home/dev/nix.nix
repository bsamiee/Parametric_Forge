{
  config,
  host,
  lib,
  osConfig,
  pkgs,
  zshInit,
  zshOrder,
  ...
}:
let
  nixIndexPackages = import osConfig.nix.registry.nix-index-database.flake { inherit pkgs; };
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
  nixYourShellInit = zshInit "nix-your-shell-init" { } ''
    ${lib.getExe config.programs.nix-your-shell.package} --absolute ${lib.escapeShellArg host.user.shell} > $out/init.zsh
  '';
in
{
  programs = {
    nix-index = {
      package = nixIndexPackages.nix-index-with-small-db;
      symlinkToCacheHome = false;
    };

    nix-index-database.comma.enable = true;

    nix-your-shell = {
      enable = true;
      nix-output-monitor.enable = false;
    };

    nix-search-tv = {
      enable = true;
      enableTelevisionIntegration = false;
      settings = {
        indexes = [
          "nixpkgs"
          "home-manager"
          "darwin"
          "noogle"
        ];
        enable_waiting_message = false;
      };
    };

    zsh.initContent = lib.mkOrder zshOrder.nixYourShell ''
      source ${nixYourShellInit}/init.zsh
    '';
  };

  home = {
    sessionVariables.COMMA_PICKER = lib.getExe commaPicker;

    packages = [
      pkgs.deadnix
      pkgs.dix
      pkgs.nix-diff
      pkgs.nix-fast-build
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
}
