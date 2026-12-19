{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) accounts models port;

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  ranks = lib.partition (name: accounts.${name}.priority != null) (lib.attrNames accounts);
  services = lib.mapAttrs (
    _: account:
    [ "drive" ] ++ lib.optional account.colab "colab" ++ lib.optional account.notebook "notebook"
  ) accounts;

  # --- [MODELS] -------------------------------------------------------------------------

  notebook = lib.importJSON ./Colab_Private_LLM.ipynb;
  servingCell = lib.findFirst (
    cell: cell.cell_type == "code" && (cell.id or null) == "chat"
  ) (throw "Colab_Private_LLM.ipynb must contain its chat cell") notebook.cells;
  programSource = lib.concatStrings servingCell.source;
  catalogParts = lib.splitString ''CATALOG = """'' programSource;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google = {
    accounts = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            priority = mkOption {
              type = types.nullOr types.ints.positive;
              default = null;
            };
            colab = mkOption {
              type = types.bool;
              default = false;
            };
            notebook = mkOption {
              type = types.bool;
              default = false;
            };
          };
        }
      );
    };
    port = mkOption {
      type = types.port;
      default = 7493;
      readOnly = true;
      description = "Loopback port of the service holding every account's Google MCP servers and Colab leases.";
    };
    models = mkOption {
      type = types.listOf (types.attrsOf types.anything);
      readOnly = true;
      default =
        if builtins.length catalogParts == 2 then
          builtins.fromJSON (lib.head (lib.splitString ''"""'' (lib.elemAt catalogParts 1)))
        else
          throw "Colab_Private_LLM.ipynb must define CATALOG";
      description = "Colab models the notebook's chat cell catalogs, in the order Pi offers them.";
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.google.accounts = {
    personal = {
      priority = 1;
      colab = true;
      notebook = true;
    };
    behyadehto = {
      priority = 2;
      colab = true;
      notebook = true;
    };
    asghar = {
      priority = 3;
      colab = true;
      notebook = true;
    };
    work = { };
  };

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      settings = (pkgs.formats.json { }).generate "google.json" {
        accounts = services;
        order = lib.sortOn (name: accounts.${name}.priority) ranks.right ++ ranks.wrong;
        inherit port models;
        inherit (config.xdg) stateHome;
        identity = config.local.ssh.identityFile;
        program = pkgs.writeText "colab-server.py" programSource;
      };
      source = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./accounts.py
          ./colab.py
        ];
      };
      google =
        pkgs.runCommandLocal "google"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "google";
          }
          ''
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.googleEnv "python"} "$out/bin/google" \
              --prefix PATH : ${lib.makeBinPath [ pkgs.openssh ]} \
              --add-flag -E --add-flag -s --add-flag ${source}/accounts.py --add-flag ${settings}
          '';
      serve = [
        (lib.getExe google)
        "serve"
      ];
    in
    {

      # --- [OPTIONS]

      options.local.antigravity.home = mkOption {
        type = types.str;
        default = "${config.home.homeDirectory}/.gemini/antigravity-cli";
        readOnly = true;
        description = "Antigravity CLI state folder holding its settings and OAuth token.";
      };

      # --- [DEFINITIONS]

      config.local.directories."700" = [ "${config.xdg.stateHome}/colab" ];

      # --- [PACKAGES]

      config.home.packages = [
        google
        pkgs.local.gemini-api
      ];

      # --- [COMPLETION]

      config.xdg.configFile."carapace/specs/google.yaml".source =
        (pkgs.formats.yaml { }).generate "carapace-google.yaml"
          {
            name = "google";
            description = "Run a Google command as one account, or serve every account";
            completion.positional = [ (lib.attrNames services ++ [ "serve" ]) ];
          };

      # --- [USER_SERVICES]

      config.systemd.user.services.google = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        Unit.Description = "Google MCP servers and Colab leases for every account";
        Service = {
          ExecStart = lib.escapeShellArgs serve;
          Restart = "always";
        };
        Install.WantedBy = [ "default.target" ];
      };

      # --- [LAUNCHD]

      config.launchd.agents.google = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
        enable = true;
        config = {
          ProgramArguments = serve;
          ProcessType = "Standard";
          KeepAlive = true;
        };
      };
    };

  config.flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      ...
    }:
    let

      # --- [PATHS]

      gwscli = "${osConfig.homebrew.prefix}/bin/gwscli";
      gwscliClient = "${config.home.homeDirectory}/Library/Application Support/gwscli/client_credentials.json";
      gamClient = "${config.home.sessionVariables.GAMCFGDIR}/client_secrets.json";
    in
    {

      # --- [ENVIRONMENT]

      home.sessionVariables.GWSCLI_TELEMETRY_ENABLED = "false";

      # --- [ACTIVATION]

      home.activation.seedGwscliClient = lib.hm.dag.entryAfter [ "retrieveOpnixSecrets" ] ''
        [[ -e ${lib.escapeShellArg gwscliClient} || ! -r ${lib.escapeShellArg gamClient} || ! -x ${lib.escapeShellArg gwscli} ]] ||
          run --quiet ${lib.escapeShellArg gwscli} auth setup --oauth_client_file=${lib.escapeShellArg gamClient} <<<Y
      '';
    };
}
