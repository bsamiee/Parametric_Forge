{
  aspects,
  config,
  inputs,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.secrets) refs vault;
  # Shells and agents receive these, with the token op itself reads.
  sessionNames = (refs |> lib.filterAttrs (_: row: row.session) |> lib.attrNames) ++ [
    "OP_SERVICE_ACCOUNT_TOKEN"
  ];

  # --- [OPNIX] --------------------------------------------------------------------------

  # opnix names each secret in camelCase; its placeholder stands for the value in templates.
  secretName = lib.toCamelCase;
  secretRows =
    names:
    lib.genAttrs' names (name: lib.nameValuePair (secretName name) { reference = refs.${name}.ref; });

  # --- [NIX_CREDENTIALS] ----------------------------------------------------------------

  nixCredentials = value: {
    aws = ''
      [default]
      aws_access_key_id = ${value "NIX_CACHE_R2_ACCESS_KEY"}
      aws_secret_access_key = ${value "NIX_CACHE_R2_SECRET_KEY"}
    '';
    tokens = ''
      access-tokens = github.com=${value "GITHUB_TOKEN"}
    '';
  };

  # The daemon's GitHub token, plus the cache keys on hosts that publish, rendered by
  # opnix on NixOS and nix-darwin alike; restart names the daemon's service there.
  nixDaemonSecrets =
    { config, restart }:
    let
      inherit (config.local.nix) secretFiles publish;
      opnix = config.services.onepassword-secrets;
      credentials = nixCredentials (name: opnix.placeholder.${secretName name});
      owner = config.local.user.username;
    in
    lib.mkMerge [
      {
        secrets = secretRows [ "GITHUB_TOKEN" ];
        templates.nixTokens = {
          path = secretFiles.tokens;
          content = credentials.tokens;
          inherit owner;
          services = [ restart ];
        };
      }
      (lib.mkIf publish {
        secrets =
          secretRows [
            "NIX_CACHE_R2_ACCESS_KEY"
            "NIX_CACHE_R2_SECRET_KEY"
          ]
          // {
            nixCacheSigningKey = {
              reference = refs.NIX_CACHE_SIGNING_KEY.ref;
              path = secretFiles.signingKey;
            };
          };
        templates.nixAwsCredentials = {
          path = secretFiles.awsCredentials;
          content = credentials.aws;
          inherit owner;
        };
      })
    ];

  # --- [BOOTSTRAP_BUNDLES] --------------------------------------------------------------

  # Installs run before opnix exists on the target, so they resolve references with one
  # `op inject` call whose parts a form feed separates.
  bundle = lib.concatMapStrings (part: part + builtins.fromJSON ''"\u000c"'');
  inject = name: "{{ ${refs.${name}.ref} }}";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.secrets = {
    vault = mkOption { type = types.str; };
    refs = mkOption {
      type = types.attrsOf (
        types.submodule (
          { name, config, ... }:
          {
            options = {
              item = mkOption {
                type = types.str;
                default = name;
              };
              field = mkOption {
                type = types.str;
                default = "token";
              };
              session = mkOption {
                type = types.bool;
                default = false;
              };
              ref = mkDerived types.str "op://${vault}/${config.item}/${config.field}";
            };
          }
        )
      );
      default = { };
    };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args.injectBundle = names: bundle (map inject names);

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.secrets = {
    vault = "Tokens";
    refs =
      lib.mapAttrs (_: row: row // { session = true; }) (
        lib.genAttrs [
          "GOOGLE_DEVELOPER_KNOWLEDGE_API_KEY"
          "GOG_KEYRING_PASSWORD"
          "EXA_API_KEY"
          "TAVILY_API_KEY"
          "CONTEXT7_API_KEY"
          "BLENDERMCP_SKETCHFAB_API_KEY"
          "BLENDERMCP_POLYPIZZA_API_KEY"
          "GITHUB_TOKEN"
          "GH_PROJECTS_TOKEN"
          "GITHUB_APP_ID"
          "GITHUB_APP_INSTALLATION_ID"
          "GITHUB_APP_PRIVATE_KEY"
          "HOSTINGER_API_TOKEN"
          "ARENA_TOKEN"
          "RAINDROP_TOKEN"
          "OPENALEX_API_KEY"
          "R2_ACCESS_KEY_ID"
          "R2_SECRET_ACCESS_KEY"
          "BACKBLAZE_ACCESS_KEY_ID"
          "BACKBLAZE_SECRET_ACCESS_KEY"
          "CLOUDFLARE_API_TOKEN"
          "OPENTOPOGRAPHY_API_KEY"
          "GODADDY_API_TOKEN"
          "CODERABBIT_API_KEY"
          "CLIMICROSOFT365_ENTRAAPPID"
          "CLIMICROSOFT365_TENANT"
          "MICROSOFT_AGENT_CERTIFICATE"
          "NODE_AUTH_TOKEN"
          "CARGO_REGISTRY_TOKEN"
        ] (_: { })
        // {
          GH_TOKEN.item = "GH_PROJECTS_TOKEN";
          TSCLI_OAUTH_CLIENT_ID.item = "TAILSCALE_OAUTH_CLIENT_ID";
          TSCLI_OAUTH_CLIENT_SECRET = {
            item = "TAILSCALE_OAUTH_CLIENT_SECRET";
            field = "credential";
          };
          AWS_ACCESS_KEY_ID.field = "credential";
          AWS_SECRET_ACCESS_KEY.field = "credential";
          DIGITALOCEAN_ACCESS_TOKEN = {
            item = "DIGITALOCEAN_TOKEN";
            field = "credential";
          };
          XCODES_USERNAME = {
            item = "APPLE_ID";
            field = "credential";
          };
          XCODES_PASSWORD = {
            item = "APPLE_ID_PASSWORD";
            field = "password";
          };
        }
      )
      // {
        NIX_CACHE_R2_ACCESS_KEY = {
          item = "NIX_CACHE_R2";
          field = "username";
        };
        NIX_CACHE_R2_SECRET_KEY = {
          item = "NIX_CACHE_R2";
          field = "password";
        };
        NIX_CACHE_SIGNING_KEY = { };
        OP_SERVICE_ACCOUNT_TOKEN = { };
        TAILSCALE_WEBHOOK_SECRET.field = "password";
        GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS = { };
        GOOGLE_WORKSPACE_SERVICE_ACCOUNT = { };
      };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.modules = {

    # --- [NIXOS]

    nixos = {

      base = {
        imports = [ aspects.nixos.secrets ];
      };

      secrets =
        { config, lib, ... }:
        let
          cfg = config.local.machineSecrets;
          opnix = config.services.onepassword-secrets;
          inherit (config.local) host user;
          inherit (config.users.users.${user.username}) group;
          secretDirGroup =
            {
              true = "onepassword-secrets";
              false = "wheel";
            }
            .${lib.boolToString host.deploy};
        in
        {
          imports = [ inputs.opnix.nixosModules.default ];

          options.local.machineSecrets = {
            dir = mkDerived types.str "/var/lib/secrets";
            opServiceAccount = mkDerived types.str "${cfg.dir}/op-service-account";
            tailscaleAuthKey = mkDerived types.str "${cfg.dir}/tailscale-auth-key";
            rootPassword = mkDerived types.str "${cfg.dir}/root-password";
          };

          config = lib.mkMerge [
            {
              systemd.tmpfiles.settings = {
                secrets.${cfg.dir}.d = {
                  mode = "0750";
                  user = "root";
                  group = secretDirGroup;
                };
                ssh.${dirOf host.keys.identityFile}.d = {
                  inherit group;
                  user = user.username;
                  mode = "0700";
                };
              };
              services.onepassword-secrets = {
                enable = opnix.secrets != { };
                users = lib.mkIf host.homeManager [ user.username ];
                secrets.userSshKey.reference = refs.${host.keys.items.user}.ref;
                templates.userSshKey = {
                  path = host.keys.identityFile;
                  inherit group;
                  content = "${opnix.placeholder.userSshKey}\n";
                  owner = user.username;
                  mode = "0600";
                };
                tokenFile = cfg.opServiceAccount;
                outputDir = "/run/secrets";
                systemdIntegration = {
                  changeDetection.hashFile = "/run/opnix/secret-hashes.json";
                  polling.enable = true;
                };
              };
            }
            (lib.mkIf opnix.enable {
              systemd.paths.opnix-secrets-watcher.enable = false;
            })
          ];
        };

      role-server =
        { config, lib, ... }:
        {
          services.onepassword-secrets = lib.mkMerge [
            (nixDaemonSecrets {
              inherit config;
              restart = "nix-daemon";
            })
            (lib.mkIf config.local.nix.publish { systemdIntegration.services = [ "nix-publish" ]; })
          ];
        };
    };

    # --- [DARWIN]

    # opnix's default token path, /etc/opnix-token, stays readable to the user through its group.
    darwin.base =
      { config, ... }:
      {
        imports = [ inputs.opnix.darwinModules.default ];

        config.services.onepassword-secrets = lib.mkMerge [
          {
            enable = true;
            users = [ config.local.user.username ];
          }
          (nixDaemonSecrets {
            inherit config;
            restart = config.launchd.daemons.nix-daemon.serviceConfig.Label;
          })
        ];
      };

    # --- [HOME_MANAGER]

    homeManager.base =
      {
        config,
        lib,
        osConfig,
        pkgs,
        zshOrder,
        ...
      }:
      let
        inherit (pkgs.stdenv.hostPlatform) isDarwin;
        inherit (config.local) host;
        opnix = config.programs.onepassword-secrets;
        secretDir = "${config.xdg.stateHome}/secrets";
        sessionFile = "${secretDir}/session.sh";
        gamDir = "${config.xdg.configHome}/gam";
        gamServiceAccount = "${gamDir}/oauth2service.json";
        stored = path: names: lib.mapAttrs (_: row: row // { inherit path; }) (secretRows names);
      in
      {
        imports = [
          inputs.opnix.homeManagerModules.default
          siteOptions
        ];

        # --- [OPTIONS]

        options.local.secrets = {
          sessionFile = mkDerived lib.types.str sessionFile;
          gamServiceAccount = mkDerived lib.types.str gamServiceAccount;
        };
        options.programs.onepassword-secrets = lib.genAttrs [ "secrets" "templates" ] (
          _:
          lib.mkOption {
            type = lib.types.attrsOf (lib.types.submodule { config.group = lib.mkDefault host.userGroup; });
          }
        );

        # --- [SECRETS]

        config.programs.onepassword-secrets = {
          enable = true;
          inherit (osConfig.services.onepassword-secrets) tokenFile;
          secrets =
            lib.concatMapAttrs (name: row: {
              ${name} = row // {
                path = "${secretDir}/${name}";
              };
            }) (secretRows sessionNames)
            // stored "${gamDir}/client_secrets.json" [ "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS" ]
            // stored gamServiceAccount [ "GOOGLE_WORKSPACE_SERVICE_ACCOUNT" ]
            // lib.optionalAttrs isDarwin {
              userSshKey = {
                reference = refs.${host.keys.items.user}.ref;
                path = "${secretDir}/userSshKey";
              };
            };
          templates = {
            # A variable the caller already set wins, so nested shells and agents keep theirs.
            session = {
              path = sessionFile;
              content = lib.concatMapStrings (
                name: "[ -n \"\${${name}-}\" ] || export ${name}='${opnix.placeholder.${secretName name}}'\n"
              ) sessionNames;
            };
          }
          // lib.optionalAttrs isDarwin {
            userSshKey = {
              path = host.keys.identityFile;
              content = "${opnix.placeholder.userSshKey}\n";
            };
          };
        };

        # --- [PACKAGES]

        config.home.packages = [ pkgs._1password-cli ];

        # --- [GAM]

        config.home.sessionVariables.GAMCFGDIR = gamDir;

        # --- [ZSH_INIT]

        config.programs.zsh.envExtra = lib.mkOrder zshOrder.env.sessionSecrets ''
          [[ ! -r ${lib.escapeShellArg sessionFile} ]] || source ${lib.escapeShellArg sessionFile}
        '';
      };
  };
}
