{
  cliLogin,
  config,
  lib,
  secretName,
  site,
  toolset,
  ...
}:
let
  inherit (config.local) colab secrets;
  oauthClient = "GOOGLE_DRIVE_MCP_CLIENT";

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  accounts = lib.filterAttrs (_: row: row ? project) toolset.google.accounts;
  grants = [
    "GOOGLE_ACCOUNTS"
    "GOOGLE_OAUTH_CLIENT_ID"
    "GOOGLE_OAUTH_CLIENT_SECRET"
  ];
  googleCredentials = grants ++ [ "GOOGLE_WORKSPACE_SERVICE_ACCOUNT" ];
in
{
  _module.args = { inherit googleCredentials; };

  # --- [CATALOG] ------------------------------------------------------------------------

  local.applications.gwscli.cask = "gwscli";

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (config.programs.onepassword-secrets) secretPaths;
      macData = "${config.home.homeDirectory}/Library/Application Support";
      gogDir = root: "${if pkgs.stdenv.hostPlatform.isDarwin then macData else root}/gogcli";
      tailscale =
        if pkgs.stdenv.hostPlatform.isDarwin then config.home.path else osConfig.services.tailscale.package;
      socket = lib.head config.local.listeners.google;
      leaseHost = config.local.host.name == site.colab.host;
      settings = (pkgs.formats.json { }).generate "google.json" (
        {
          client = secretPaths.${secretName oauthClient};
          idleSeconds = 60 * 60;
          accounts = lib.mapAttrs (name: account: {
            inherit (account) services;
            adc = "${config.xdg.stateHome}/google/${name}/adc.json";
            gemini = lib.mapNullable (key: secretPaths.${secretName key}) (account.geminiKey or null);
          }) accounts;
          identity = config.local.host.keys.identityFile;
        }
        // lib.optionalAttrs leaseHost {
          inherit (colab) model;
          program = ./server.py;
        }
      );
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
      local.directories."700" = [ "${config.xdg.stateHome}/google" ];

      # --- [SECRETS]

      programs.onepassword-secrets.secrets = lib.genAttrs' ([ oauthClient ] ++ grants) (
        name: lib.nameValuePair (secretName name) { reference = secrets.refs.${name}.ref; }
      );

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
            serviceConfig = {
              KillMode = "mixed";
              Restart = "on-failure";
            };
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

      home.packages = [ google ];

      # --- [ACTIVATION]

      local.activationStamps.googleAccounts = {
        key = builtins.toJSON {
          inherit (toolset) google;
          inherit (toolset.environment) GOG_KEYRING_BACKEND;
          signin = ./signin.py;
          login = ../login.jq;
        };
        paths = map (name: secretPaths.${secretName name}) (
          googleCredentials ++ [ "GOG_KEYRING_PASSWORD" ]
        );
        existPaths =
          lib.concatMap (name: [
            "${config.xdg.stateHome}/google/${name}/adc.json"
            "${config.xdg.configHome}/gcloud/configurations/config_${name}"
          ]) (lib.attrNames accounts)
          ++ [
            "${config.xdg.configHome}/gcloud/active_config"
            "${config.xdg.configHome}/gcloud/application_default_credentials.json"
            "${gogDir config.xdg.configHome}/config.json"
            "${gogDir config.xdg.dataHome}/credentials.json"
            "${gogDir config.xdg.dataHome}/keyring"
          ];
      };
      home.activation.googleAccounts = lib.hm.dag.entryAfter [ "retrieveOpnixSecrets" ] ''
        export PATH=${lib.makeBinPath [ pkgs.gogcli ]}:$PATH
        export GOG_KEYRING_BACKEND=${toolset.environment.GOG_KEYRING_BACKEND}
        export GOG_KEYRING_PASSWORD="$(<${lib.escapeShellArg secretPaths.gogKeyringPassword})"
        ${lib.getExe pkgs.jq} ${cliLogin secretPaths googleCredentials} |
          ${lib.getExe pkgs.jq} .google |
          run ${lib.getExe pkgs.local.python} ${./signin.py}
      '';
      home.activation.googleServe = lib.mkIf leaseHost (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          run --quiet ${lib.getExe' tailscale "tailscale"} serve --bg --https=${toString socket.port} http://${socket.address}:${toString socket.port}
        ''
      );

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
