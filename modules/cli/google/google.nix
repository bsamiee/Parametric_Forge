{
  config,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google) slots;

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  accounts = lib.mapAttrs (
    _: slot: [ "drive" ] ++ lib.optional slot.colab "colab" ++ lib.optional slot.notebook "notebook"
  ) slots;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.google.slots = mkOption {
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

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.google.slots = {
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
  config.local.secrets.signIns = {
    GOOGLE_ADC = cfg: "${cfg.xdg.configHome}/gcloud/application_default_credentials.json";
    ANTIGRAVITY_OAUTH = cfg: "${cfg.local.antigravity.home}/antigravity-oauth-token";
  }
  // (
    slots
    |> lib.mapAttrs' (
      name: slot:
      lib.nameValuePair (lib.concatStringsSep "_" (
        [ "GOOGLE" ]
        ++ lib.optional slot.colab "COLAB"
        ++ [
          "ADC"
          (lib.toUpper name)
        ]
      )) (cfg: "${cfg.xdg.stateHome}/${if slot.colab then "colab" else "google"}/${name}/adc.json")
    )
  );

  # --- [CATALOG] ------------------------------------------------------------------------

  config.local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.base =
    { config, pkgs, ... }:
    let
      python = pkgs.python3.withPackages (p: [
        (p.overrideScope (final: _: { mcp = final.mcp_1; })).fastmcp
        p.google-auth
        p.requests
      ]);
      settings = (pkgs.formats.json { }).generate "google.json" {
        inherit accounts;
        inherit (config.xdg) stateHome;
      };
      google = pkgs.runCommandLocal "google" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; } ''
        makeBinaryWrapper ${lib.getExe python} "$out/bin/google" \
          --add-flag -I --add-flag ${./accounts.py} --add-flag ${settings}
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
            description = "Run a Google command as one account";
            completion.positional = [ (lib.attrNames accounts) ];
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

      home.activation.seedGwscliClient = lib.hm.dag.entryAfter [ "injectSecretsFromVault" ] ''
        [[ -e ${lib.escapeShellArg gwscliClient} || ! -r ${lib.escapeShellArg gamClient} || ! -x ${lib.escapeShellArg gwscli} ]] ||
          run --quiet ${lib.escapeShellArg gwscli} auth setup --oauth_client_file=${lib.escapeShellArg gamClient} <<<Y
      '';
    };
}
