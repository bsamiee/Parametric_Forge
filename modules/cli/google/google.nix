{
  config,
  lib,
  secretName,
  ...
}:
let
  inherit (config.local) colab secrets;
  oauthClient = "GOOGLE_DRIVE_MCP_CLIENT";

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  accounts =
    lib.mapAttrs
      (name: geminiKey: {
        inherit geminiKey;
        services = [
          "drive"
          "colab"
          "notebook"
        ]
        ++ lib.optional (name == "personal") "docs";
      })
      {
        personal = "GEMINI_API_KEY";
        behyadehto = "GEMINI_API_KEY_BEHYADEHTO";
        asghar = "GEMINI_API_KEY_ASGHAR";
      }
    // {
      work.services = [ "drive" ];
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.refs =
    lib.genAttrs (lib.catAttrs "geminiKey" (lib.attrValues accounts)) (_: {
      session = true;
    })
    // {
      ${oauthClient}.field = "notesPlain";
    };

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.programs.onepassword-secrets) secretPaths;
      socket = lib.head config.local.listeners.google;
      settings = (pkgs.formats.json { }).generate "google.json" {
        inherit (colab) model;
        client = secretPaths.${secretName oauthClient};
        active = "${config.xdg.stateHome}/colab/adc.json";
        idleMinutes = 60;
        accounts = lib.mapAttrs (name: account: {
          inherit (account) services;
          adc = "${config.xdg.stateHome}/google/${name}/adc.json";
          gemini = lib.mapNullable (key: secretPaths.${secretName key}) (account.geminiKey or null);
        }) accounts;
        identity = config.local.host.keys.identityFile;
        program = ./server.py;
      };
      source = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./accounts.py
          ./colab.py
          ./gateway.py
        ];
      };
      google =
        pkgs.runCommandLocal "google"
          {
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            meta.mainProgram = "google";
          }
          ''
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.colabEnv "python"} "$out/bin/google" \
              --prefix PATH : ${lib.makeBinPath [ pkgs.openssh ]} \
              --add-flag -E --add-flag -s --add-flag ${source}/accounts.py --add-flag ${settings}
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.colabEnv "colab"} "$out/bin/colab" \
              --prefix PATH : ${lib.makeBinPath [ pkgs.openssh ]} \
              --set-default COLAB_CLI_PUBLIC_API true
          '';
    in
    {

      # --- [DEFINITIONS]

      local.listeners.google = [ { port = 7493; } ];
      local.directories."700" = [
        "${config.xdg.stateHome}/google"
        "${config.xdg.stateHome}/colab"
      ];

      # --- [SECRETS]

      programs.onepassword-secrets.secrets.${secretName oauthClient}.reference =
        secrets.refs.${oauthClient}.ref;

      # --- [SERVICE]

      home.services.google = {
        process.argv = [
          (lib.getExe google)
          "serve"
        ];
        systemd = {
          service = {
            wantedBy = [ ];
            requires = [ "google.socket" ];
            serviceConfig.Restart = "on-failure";
          };
          sockets."" = {
            wantedBy = [ "sockets.target" ];
            listenStreams = [ "${socket.address}:${toString socket.port}" ];
          };
        };
      };
      launchd.agents.google.config = {
        KeepAlive = false;
        Sockets.http = {
          SockNodeName = socket.address;
          SockServiceName = toString socket.port;
        };
      };

      # --- [PACKAGES]

      home.packages = [
        google
        pkgs.local.gemini-api
      ];

      # --- [COMPLETION]

      xdg.configFile."carapace/specs/google.yaml".source =
        (pkgs.formats.yaml { }).generate "carapace-google.yaml"
          {
            name = "google";
            description = "Run a Google command as one account, or serve every account";
            completion.positional = [ (lib.attrNames accounts ++ [ "serve" ]) ];
          };
    };

  flake.modules.homeManager.darwin =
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
