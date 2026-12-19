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
  workstation = [
    "XCODES_USERNAME"
    "XCODES_PASSWORD"
    "BLENDERMCP_SKETCHFAB_API_KEY"
    "BLENDERMCP_POLYPIZZA_API_KEY"
    "ARENA_TOKEN"
    "RAINDROP_TOKEN"
    "DIGITALOCEAN_ACCESS_TOKEN"
    "GODADDY_API_TOKEN"
    "OPENALEX_API_KEY"
    "OPENTOPOGRAPHY_API_KEY"
    "TAVILY_API_KEY"
    "EXA_API_KEY"
    "CONTEXT7_API_KEY"
    "CLIMICROSOFT365_ENTRAAPPID"
    "CLIMICROSOFT365_TENANT"
    "MICROSOFT_AGENT_CERTIFICATE"
  ];

  # --- [OPNIX] --------------------------------------------------------------------------

  # opnix names each secret in camelCase; its placeholder stands for the value in templates.
  secretName = lib.toCamelCase;
  secretRows =
    names:
    lib.genAttrs' names (name: lib.nameValuePair (secretName name) { reference = refs.${name}.ref; });

  # --- [NIX_CREDENTIALS] ----------------------------------------------------------------

  nixDaemonSecrets =
    config:
    let
      opnix = config.services.onepassword-secrets;
      darwin = config.local.host.class == "darwin";
    in
    {
      secrets =
        secretRows [ "GITHUB_TOKEN" ]
        // lib.optionalAttrs config.services.niks3-auto-upload.enable {
          niks3Token.reference = refs.NIKS3_TOKEN.ref;
        };
      templates.nixTokens = {
        path = config.local.nix.secretFiles.tokens;
        content = "access-tokens = github.com=${opnix.placeholder.githubToken}\n";
        owner = config.local.user.username;
        services = lib.optional (!darwin) "nix-daemon";
      };
    };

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
        NIKS3_TOKEN.field = "password";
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
        {
          config,
          lib,
          utils,
          ...
        }:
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
            .${lib.boolToString (host.install != null)};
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
            { services.onepassword-secrets = nixDaemonSecrets config; }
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
                  services = lib.optional (
                    host.homeManager && !config.home-manager.startAsUserService
                  ) "home-manager-${utils.escapeSystemdPath user.username}";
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
          (nixDaemonSecrets config)
        ];
        config.launchd.daemons.nix-tokens-reload.serviceConfig = {
          WatchPaths = [ config.local.nix.secretFiles.tokens ];
          ProgramArguments = [
            "/bin/launchctl"
            "kickstart"
            "-k"
            "system/${config.launchd.daemons.nix-daemon.serviceConfig.Label}"
          ];
        };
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
        sessionNames =
          (
            refs
            |> lib.filterAttrs (
              name: row: row.session && (lib.elem "workstation" host.roles || !lib.elem name workstation)
            )
            |> lib.attrNames
          )
          ++ [ "OP_SERVICE_ACCOUNT_TOKEN" ];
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
            session = {
              path = sessionFile;
              content =
                lib.concatMapStrings (name: ''
                  [ -n "''${${name}-}" ] || export ${name}="$(cat ${
                    lib.escapeShellArg opnix.secrets.${secretName name}.path
                  })"
                '') sessionNames
                + ''
                  [ -n "''${GH_TOKEN-}" ] || export GH_TOKEN="$GH_PROJECTS_TOKEN"
                '';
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
