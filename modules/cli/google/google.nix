{
  config,
  lib,
  secretName,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.google)
    accounts
    idleMinutes
    model
    port
    ;

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  ranks = lib.partition (name: accounts.${name}.priority != null) (lib.attrNames accounts);
  services = lib.mapAttrs (
    _: account:
    [ "drive" ] ++ lib.optional account.colab "colab" ++ lib.optional account.notebook "notebook"
  ) accounts;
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
      description = "Loopback port of the service holding every account's Google MCP servers and Colab leases.";
    };
    idleMinutes = mkOption {
      type = types.ints.positive;
      default = 60;
      description = "Idle minutes before releasing an unused Colab runtime.";
    };
    model = mkOption {
      type = types.attrsOf types.anything;
      readOnly = true;
      default = {
        id = "deepseek-v4.1-flash-1214";
        name = "DeepSeek V4.1 Flash 1214 · Abliterated · G4";
        spec = {
          variant = "VARIANT_GPU";
          accelerator = "G4";
          shape = "SHAPE_STANDARD";
        };
        window = 1048576;
        reply = 262144;
        reasoning = 393216;
        efforts = {
          minimal = null;
          medium = null;
          max = "max";
        };
        engine = {
          release = "b13494";
          cuda = {
            "12.8" = [
              "c772979a0a63b34178b93a1b073ac85d5fd0679f27d05b3a33c021dd42080908"
              "61188948e25ae88fb22334c82de41ef35598121f562ccccae15a93f0f92a5b4f"
            ];
            "13.5" = [
              "f614e7aa7bd2924fd92f0373f0c376432390e8efd5b4365fa7bd32c517310167"
              "24f9759b71a07a7e4b3a1f410a58f224202a06fddb6de5d69bed42dd1464fa52"
            ];
          };
        };
        repository = "heabsy/DeepSeek-V4.1-Flash-1214-Uncensored-GGUF";
        revision = "17865429d93c45f455aeac8f08ef6f19edc8d833";
        projector = "mmproj-DeepSeek-V4.1-Flash-1214-BF16.gguf";
        switches = [
          "-ngl"
          "99"
          "--fit"
          "off"
          "-ot"
          "blk\\.([0-9]|1[0-9]|2[0-7])\\.ffn_.*_exps\\.=CPU"
          "--cache-type-k"
          "f16"
          "--cache-type-v"
          "f16"
          "--lazy-mode"
          "on"
          "--no-repack"
          "--spec-type"
          "ngram-mod"
          "--image-max-tokens"
          "1024"
          "-ub"
          "512"
          "-b"
          "512"
          "--temp"
          "1.0"
          "--top-k"
          "0"
          "--top-p"
          "1.0"
          "--min-p"
          "0"
        ];
        files = [
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00001-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00004-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00005-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00006-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00007-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00008-of-00008.gguf"
        ];
        inMemory = [
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00002-of-00008.gguf"
          "HC-Q3_K_M/DeepSeek-V4.1-Flash-1214-Uncensored-HC-Q3_K_M-00003-of-00008.gguf"
        ];
      };
      description = "Abliterated DeepSeek V4.1 Flash 1214 build served on Colab G4.";
    };
  };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.google.accounts = {
    personal = {
      priority = 1;
      colab = true;
      notebook = true;
      geminiKey = "GEMINI_API_KEY";
    };
    behyadehto = {
      priority = 2;
      colab = true;
      notebook = true;
      geminiKey = "GEMINI_API_KEY_BEHYADEHTO";
    };
    asghar = {
      priority = 3;
      colab = true;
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
      order = lib.sortOn (name: accounts.${name}.priority) ranks.right ++ ranks.wrong;
      firstColab = lib.findFirst (name: accounts.${name}.colab) null order;
      settings = (pkgs.formats.json { }).generate "google.json" {
        accounts = services;
        inherit
          idleMinutes
          model
          order
          port
          ;
        inherit (config.xdg) stateHome;
        geminiKeys =
          accounts
          |> lib.filterAttrs (_: account: account.geminiKey != null)
          |> lib.mapAttrs (
            _: account: config.programs.onepassword-secrets.secrets.${secretName account.geminiKey}.path
          );
        identity = config.local.host.keys.identityFile;
        program = ./server.py;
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
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.colabEnv "python"} "$out/bin/google" \
              --prefix PATH : ${lib.makeBinPath [ pkgs.openssh ]} \
              --add-flag -E --add-flag -s --add-flag ${source}/accounts.py --add-flag ${settings}
            makeBinaryWrapper ${lib.getExe' pkgs.local.uv-tools.colabEnv "colab"} "$out/bin/colab" \
              --prefix PATH : ${lib.makeBinPath [ pkgs.openssh ]}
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

      config.local.listeners.google = [ { inherit port; } ];
      config.local.directories."700" = [ "${config.xdg.stateHome}/colab" ];

      # --- [PACKAGES]

      config.home.packages = [
        google
        pkgs.local.gemini-api
      ];

      # --- [ACTIVATION]

      config.home.activation.seedColabActive = lib.mkIf (firstColab != null) (
        lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          [[ -e ${lib.escapeShellArg "${config.xdg.stateHome}/colab/adc.json"} || ! -r ${lib.escapeShellArg "${config.xdg.stateHome}/colab/${firstColab}/adc.json"} ]] ||
            run --quiet cp -p ${lib.escapeShellArg "${config.xdg.stateHome}/colab/${firstColab}/adc.json"} ${lib.escapeShellArg "${config.xdg.stateHome}/colab/adc.json"}
        ''
      );

      # --- [COMPLETION]

      config.xdg.configFile."carapace/specs/google.yaml".source =
        (pkgs.formats.yaml { }).generate "carapace-google.yaml"
          {
            name = "google";
            description = "Run a Google command as one account, or serve every account";
            completion.positional = [ (lib.attrNames services ++ [ "serve" ]) ];
          };

      # --- [USER_SERVICES]

      config.systemd.user.services.colab = lib.mkIf pkgs.stdenv.hostPlatform.isLinux {
        Unit.Description = "Google MCP servers and Colab leases for every account";
        Service = {
          ExecStart = lib.escapeShellArgs serve;
          Restart = "always";
        };
        Install.WantedBy = [ "default.target" ];
      };

      # --- [LAUNCHD]

      config.launchd.agents.colab = lib.mkIf pkgs.stdenv.hostPlatform.isDarwin {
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
