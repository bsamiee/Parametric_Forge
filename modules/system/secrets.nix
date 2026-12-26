{
  aspects,
  config,
  inputs,
  lib,
  mkDerived,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.secrets) refs vault;

  # --- [OPNIX] --------------------------------------------------------------------------

  secretName = lib.toCamelCase;
  secretRows =
    names:
    lib.genAttrs' names (name: lib.nameValuePair (secretName name) { reference = refs.${name}.ref; });

  # --- [SYSTEM_SECRETS] -----------------------------------------------------------------

  systemSecrets =
    config:
    let
      opnix = config.services.onepassword-secrets;
      inherit (config.local) host;
    in
    {
      secrets = secretRows [ "GITHUB_TOKEN" ] // {
        niks3Token.reference = refs.NIKS3_TOKEN.ref;
        userSshKey.reference = refs.${host.keys.items.user}.ref;
      };
      templates.userSshKey = {
        path = host.keys.identityFile;
        content = "${opnix.placeholder.userSshKey}\n";
        owner = host.user;
        group = host.userGroup;
      };
      templates.nixTokens = {
        path = config.local.nix.tokenFile;
        content = "access-tokens = github.com=${opnix.placeholder.githubToken}\n";
        owner = host.user;
        services = lib.optional (host.class == "nixos") "nix-daemon";
      };
    };

  # --- [BOOTSTRAP_BUNDLES] --------------------------------------------------------------

  bundle = lib.concatMapStrings (part: part + builtins.fromJSON ''"\u000c"'');
  inject = name: "{{ ${refs.${name}.ref} }}";
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.secrets = {
    account = mkOption {
      type = types.str;
      default = "my.1password.com";
    };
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
                type = types.coercedTo types.bool lib.const (types.functionTo types.bool);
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

  config._module.args = {
    inherit secretName;
    injectBundle = names: bundle (map inject names);
  };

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
          "BOAT_API_KEY"
          "OPENTOPOGRAPHY_API_KEY"
          "GODADDY_API_TOKEN"
          "CODERABBIT_API_KEY"
          "CLIMICROSOFT365_ENTRAAPPID"
          "CLIMICROSOFT365_TENANT"
          "MICROSOFT_AGENT_CERTIFICATE"
          "NODE_AUTH_TOKEN"
          "CARGO_REGISTRY_TOKEN"
          "AWS_ACCESS_KEY_ID"
          "AWS_SECRET_ACCESS_KEY"
          "DIGITALOCEAN_ACCESS_TOKEN"
          "DOPPLER_TOKEN"
          "DOCKER_AUTH_CONFIG"
          "RHINO_TOKEN"
        ] (_: { })
        // {
          TSCLI_OAUTH_CLIENT_ID.item = "TAILSCALE_OAUTH_CLIENT_ID";
          TSCLI_OAUTH_CLIENT_SECRET.item = "TAILSCALE_OAUTH_CLIENT_SECRET";
          XCODES_USERNAME.item = "APPLE_ID";
          XCODES_PASSWORD.item = "APPLE_ID_PASSWORD";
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
        BOATPARTY_BOAT_API_KEY = {
          item = "BOAT_API_KEY";
          session = true;
        };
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
          inherit (config.local) host user;
          inherit (config.users.users.${user.username}) group;
        in
        {
          imports = [ inputs.opnix.nixosModules.default ];

          options.local.machineSecrets = {
            dir = mkDerived types.str "/var/lib/secrets";
            opServiceAccount = mkDerived types.str "${cfg.dir}/op-service-account";
            tailscaleAuthKey = mkDerived types.str "${cfg.dir}/tailscale-auth-key";
            rootPassword = mkDerived types.str "${cfg.dir}/root-password";
          };

          config = {
            systemd.paths.opnix-secrets-watcher.enable = false;
            systemd.tmpfiles.settings = {
              secrets.${cfg.dir}.d = {
                mode = "0750";
                user = "root";
                group = "onepassword-secrets";
              };
              ssh.${dirOf host.keys.identityFile}.d = {
                inherit group;
                user = user.username;
                mode = "0700";
              };
            };
            services.onepassword-secrets = lib.mkMerge [
              (systemSecrets config)
              {
                enable = true;
                users = lib.mkIf host.homeManager [ user.username ];
                tokenFile = cfg.opServiceAccount;
                outputDir = "/run/secrets";
                systemdIntegration = {
                  services = lib.optional (
                    host.homeManager && !config.home-manager.startAsUserService
                  ) "home-manager-${utils.escapeSystemdPath user.username}";
                  changeDetection.hashFile = "/run/opnix/secret-hashes.json";
                  polling.enable = false;
                };
              }
            ];
          };
        };

    };

    # --- [DARWIN]

    darwin.base =
      { config, ... }:
      let
        inherit (config.local) host;
        inherit (config.home-manager.users.${host.user}.local) activationForced;
      in
      {
        imports = [ inputs.opnix.darwinModules.default ];

        config.services.onepassword-secrets = lib.mkMerge [
          {
            enable = true;
            users = [ config.local.user.username ];
          }
          (systemSecrets config)
        ];
        config.system.activationScripts.extraActivation.text = ''
          install -d -m 0700 -o ${host.user} -g ${host.userGroup} ${lib.escapeShellArg (dirOf host.keys.identityFile)}
          ! ${activationForced} || ${config.launchd.daemons.opnix-secrets.command}
        '';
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
        inherit (config.local) host;
        opnix = config.programs.onepassword-secrets;
        sessionNames =
          refs |> lib.filterAttrs (_: row: row.session pkgs.stdenv.hostPlatform) |> lib.attrNames;
        sessionPaths = lib.genAttrs sessionNames (name: opnix.secretPaths.${secretName name}) // {
          OP_SERVICE_ACCOUNT_TOKEN = opnix.tokenFile;
        };
        secretDir = "${config.xdg.stateHome}/secrets";
        sessionFile = "${secretDir}/session.sh";
        gamDir = "${config.xdg.configHome}/gam";
        gamServiceAccount = "${gamDir}/oauth2service.json";
        stored = path: names: lib.mapAttrs (_: row: row // { inherit path; }) (secretRows names);
      in
      {
        imports = [
          inputs.opnix.homeManagerModules.default
        ];

        # --- [OPTIONS]

        options.local.secrets = {
          sessionFile = mkDerived lib.types.str sessionFile;
          gamServiceAccount = mkDerived lib.types.str gamServiceAccount;
          derived = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
          };
        };
        options.programs.onepassword-secrets =
          lib.mapAttrs
            (
              _: defaults:
              lib.mkOption {
                type = lib.types.attrsOf (
                  lib.types.submodule (
                    { name, ... }:
                    {
                      config = lib.mapAttrs (_: lib.mkDefault) ({ group = host.userGroup; } // defaults name);
                    }
                  )
                );
              }
            )
            {
              secrets = name: { path = "${secretDir}/${name}"; };
              templates = _: { };
            };

        # --- [SECRETS]

        config.programs.onepassword-secrets = {
          enable = true;
          inherit (osConfig.services.onepassword-secrets) tokenFile;
          secrets =
            secretRows sessionNames
            // stored "${gamDir}/client_secrets.json" [ "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS" ]
            // stored gamServiceAccount [ "GOOGLE_WORKSPACE_SERVICE_ACCOUNT" ];
          templates.session = {
            path = sessionFile;
            content =
              lib.concatMapAttrsStringSep "" (name: path: ''
                [ -n "''${${name}-}" ] || [ ! -r ${lib.escapeShellArg path} ] || { ${name}=$(<${lib.escapeShellArg path}) && export ${name}; }
              '') sessionPaths
              + ''
                [ -n "''${GH_TOKEN-}" ] || [ -z "''${GH_PROJECTS_TOKEN-}" ] || export GH_TOKEN="$GH_PROJECTS_TOKEN"
              ''
              + lib.concatMapAttrsStringSep "" (name: word: ''
                [ -n "''${${name}-}" ] || export ${name}="${word}"
              '') config.local.secrets.derived;
          };
        };

        config.local.activationStamps.retrieveOpnixSecrets.existPaths =
          lib.attrValues opnix.secretPaths ++ lib.catAttrs "path" (lib.attrValues opnix.templates);

        # --- [SESSION_VARIABLES]

        config.home.sessionVariables.GAMCFGDIR = gamDir;

        # --- [PACKAGES]

        config.home.packages = [ pkgs._1password-cli ];

        # --- [SHELL_INIT]

        config.programs.bash.initExtra = ''
          [[ ! -r ${lib.escapeShellArg sessionFile} ]] || source ${lib.escapeShellArg sessionFile}
        '';
        config.programs.zsh.envExtra = lib.mkOrder zshOrder.env.sessionSecrets ''
          [[ ! -r ${lib.escapeShellArg sessionFile} ]] || source ${lib.escapeShellArg sessionFile}
        '';
      };
  };
}
