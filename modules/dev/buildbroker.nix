{ launchdJob, ... }:
{
  flake.modules.homeManager.dev =
    {
      config,
      lib,
      osConfig,
      pkgs,
      zshOrder,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (osConfig.local.env) buildbrokerBin;

      # --- [PATHS] ----------------------------------------------------------------------

      buildbroker = lib.getExe pkgs.local.buildbroker;
      runtimeDir = "${config.xdg.stateHome}/buildbroker";

      # --- [WRAPPED_TOOLS] --------------------------------------------------------------

      wrappedTools = [
        "cargo"
        "make"
        "ninja"
      ];
    in
    lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {

      # --- [DEFINITIONS] ----------------------------------------------------------------

      # Runs after mise's hook-env, which puts its tools first
      local.agentEnv = lib.mkAfter ''
        PATH=${buildbrokerBin}:''${PATH//${lib.escape [ "/" ] buildbrokerBin}:/}
      '';

      # --- [PACKAGES] -------------------------------------------------------------------

      home.packages = [
        pkgs.local.buildbroker
        # /usr/bin/make 3.81 predates fifo jobservers and reads the pool's flags as unlimited jobs
        pkgs.gnumake
      ];

      # --- [BUILDBROKER] ----------------------------------------------------------------

      # tmp_cleaner deletes a running daemon's socket from the default directory in /tmp
      home.sessionVariables.BUILDBROKER_RUNTIME_DIR = runtimeDir;

      # --- [ACTIVATION] -----------------------------------------------------------------

      home.activation.buildbrokerWrappers = lib.hm.dag.entryAfter [ "linkGeneration" ] ''
        (
          export XDG_DATA_HOME=${lib.escapeShellArg config.xdg.dataHome} PATH=${lib.escapeShellArg buildbrokerBin}:$PATH
          while read -r tool; do
            case $tool in
              ${lib.concatStringsSep "|" wrappedTools}) ;;
              *) run ${buildbroker} remove-wrapper "$tool" ;;
            esac
          done < <(${buildbroker} list-wrappers)
          for tool in ${lib.escapeShellArgs wrappedTools}; do
            run ${buildbroker} add-wrapper "$tool"
          done
        )
      '';

      # --- [LAUNCHD] --------------------------------------------------------------------

      launchd.agents.buildbroker = {
        enable = true;
        config = launchdJob {
          name = "buildbroker";
          argv = [
            buildbroker
            "start"
          ];
          inherit (host) logDir;
          extra = {
            # Detaches its daemon and exits, as a build finding none starts one itself
            RunAtLoad = true;
            # Builds wait on the daemon's grants, so it runs ahead of them
            ProcessType = "Interactive";
          };
        };
      };

      # --- [ZSH_INIT] -------------------------------------------------------------------

      # Every step that puts tools on PATH runs before these
      programs.zsh = {
        envExtra = lib.mkOrder zshOrder.env.buildbroker ''
          path=(${buildbrokerBin} $path)
        '';

        initContent = lib.mkOrder zshOrder.buildbroker ''
          _buildbroker_path() { path=(${buildbrokerBin} $path) }
          add-zsh-hook chpwd _buildbroker_path
        '';
      };
    };
}
