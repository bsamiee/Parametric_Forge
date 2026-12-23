{
  config,
  lib,
  secretName,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) accounts port;

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  services = lib.mapAttrs (
    _: account: [ "drive" ] ++ lib.optional account.notebook "notebook"
  ) accounts;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google = {
    accounts = mkOption {
      type = types.attrsOf (
        types.submodule {
          options = {
            notebook = mkOption {
              type = types.bool;
              default = false;
            };
            geminiKey = mkOption {
              type = types.nullOr types.str;
              default = null;
              description = "Secret holding the account's Gemini API key.";
            };
          };
        }
      );
    };
    port = mkOption {
      type = types.port;
      default = 7493;
      readOnly = true;
      description = "Loopback port of the service holding every account's Google MCP servers.";
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.google.accounts = {
    personal = {
      notebook = true;
      geminiKey = "GEMINI_API_KEY";
    };
    behyadehto = {
      notebook = true;
      geminiKey = "GEMINI_API_KEY_BEHYADEHTO";
    };
    asghar = {
      notebook = true;
      geminiKey = "GEMINI_API_KEY_ASGHAR";
    };
    work = { };
  };

  config.local.secrets.refs =
    lib.catAttrs "geminiKey" (lib.attrValues accounts)
    |> lib.remove null
    |> (
      names:
      lib.genAttrs names (_: {
        session = true;
      })
    );

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      settings = (pkgs.formats.json { }).generate "google.json" {
        accounts = services;
        inherit port;
        inherit (config.xdg) stateHome;
        geminiKeys =
          accounts
          |> lib.filterAttrs (_: account: account.geminiKey != null)
          |> lib.mapAttrs (
            _: account: config.programs.onepassword-secrets.secrets.${secretName account.geminiKey}.path
          );
      };
      google =
        pkgs.runCommandLocal "google"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "google";
          }
          ''
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.googleEnv "python"} "$out/bin/google" \
              --add-flag -E --add-flag -s --add-flag ${./accounts.py} --add-flag ${settings}
          '';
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

      config.local.listeners.google = [ { inherit port; } ];
      config.local.directories."700" = [ "${config.xdg.stateHome}/google" ];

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

      # --- [SERVICE]

      config.home.services.google.process.argv = [
        (lib.getExe google)
        "serve"
      ];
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
