{
  agentVariables,
  config,
  lib,
  mkDerived,
  secretName,
  setupCheckout,
  ...
}:
let
  inherit (config.local) hosts secrets;

  # --- [PROVIDERS] ----------------------------------------------------------------------

  instances = {
    codex = {
      driver = "codex";
      config.setupMode = "existing";
    };
    claudeAgent.driver = "claudeAgent";
    cursor.driver = "cursor";
    pi_colab = {
      driver = "pi";
      displayName = "Colab";
      config.binaryPath = "pi-colab";
    };
  }
  //
    lib.mapAttrs'
      (
        account: displayName:
        lib.nameValuePair "antigravity_${account}" {
          inherit displayName;
          driver = "antigravity";
          environment = [
            {
              name = "AGY_CLI_FORCE_FILE_TOKEN_STORAGE";
              value = "1";
              sensitive = false;
            }
          ];
        }
      )
      {
        personal = "Primary";
        behyadehto = "Behyadehto";
        asghar = "Asghar";
      };

  # --- [DESKTOP_MCPS] -------------------------------------------------------------------

  desktopMcpServers = [
    "plugin:adobe:atelier"
    "plugin:blender:blender"
    "plugin:blender:mcp-for-blender"
    "plugin:cpp:unreal-mcp"
    "plugin:media:voicebox"
    "plugin:rhino:rhino-mcp-platform"
    "plugin:tool:airtable"
    "plugin:tool:parallels"
    "plugin:tool:rasad"
    "plugin:tool:raycast"
  ];

  # --- [SERVICE_ENVIRONMENT] ------------------------------------------------------------

  tokens = [
    "OP_SERVICE_ACCOUNT_TOKEN"
    "GH_PROJECTS_TOKEN"
    "RAINDROP_TOKEN"
  ];
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      { config, pkgs, ... }:
      let
        inherit (config.local) host user;
        json = pkgs.formats.json { };
        cfg = config.local.t3;
      in
      {

        # --- [OPTIONS]

        options.local.t3 = {
          settings = lib.mkOption {
            type = lib.types.attrsOf (
              lib.types.submodule {
                options = {
                  value = lib.mkOption { type = json.type; };
                  locked = lib.mkOption {
                    type = lib.types.bool;
                    default = true;
                  };
                };
              }
            );
            default = { };
            description = "Server settings of the managed policy by dot path, as `t3 policy settings` lists them.";
          };
          limits = lib.mkOption {
            inherit (json) type;
            default = { };
            description = "Limits of the managed policy.";
          };
          policy = mkDerived lib.types.path (
            json.generate "policy.json" (
              {
                inherit (cfg) settings;
                schemaVersion = 1;
                organization = user.flakeRepository;
                supportUrl = "https://github.com/${
                  user.repositories.${user.flakeRepository}.owner
                }/${user.flakeRepository}";
              }
              // lib.optionalAttrs (cfg.limits != { }) { inherit (cfg) limits; }
            )
          );
        };

        # --- [DEFINITIONS]

        config.local.t3.settings = lib.mapAttrs (_: value: { inherit value; }) (
          {

            # --- [IDENTITY]

            environmentName = host.name;

            # --- [WORKTREES]

            addProjectBaseDirectory = host.devRoot;
            worktreesDirectory = "${host.devRoot}/.worktrees/t3";
            defaultThreadEnvMode = "worktree";
            fastWorktreeCheckout = true;
            worktreeCleanup = {
              mode = "custom";
              rules = {
                worktreeKeepWhen = "uncommitted-changes";
                worktreeAfterDays = null;
                worktreeSettledAfterDays = 0;
                worktreeOnMerge = true;
                worktreeOnDelete = true;
                worktreeUnchanged = true;
              };
            };
            "storageCleanup.browserArtifactsAfterDays" = 7;
            "storageCleanup.logsAfterDays" = 1;

            # --- [POWER]

            keepAwakeWhileAgentsWork = !lib.elem "server" host.roles;
            "backgroundActivity.profile" = "custom";
            "backgroundActivity.baseProfile" = "performance";
            "backgroundActivity.overrides.providerHealthRefreshInterval" = 10 * 60 * 1000;

            # --- [THREADS]

            idleCompaction = "beforeCacheExpires";
            backgroundCompactionEnabled = true;
            deleteOldToolCalls = true;
            snoozeLimitedThreads = true;
            autoResumeLimitedThreads = true;
            promptSuggestionsEnabled = false;
            threadGroupsEnabled = true;
            workflowsEnabled = true;
            sidebarAutoSettleKeepPullRequests = true;

            # --- [MODELS]

            defaultModelSelection = {
              instanceId = "codex";
              model = "gpt-6.3-astra";
              options = [
                {
                  id = "reasoningEffort";
                  value = "high";
                }
                {
                  id = "serviceTier";
                  value = "default";
                }
                {
                  id = "cyberAccessProgram";
                  value = "standard";
                }
              ];
            };
            fallbackModelSelection = {
              instanceId = "claudeAgent";
              model = "claude-opus-5-6";
              options = [
                {
                  id = "effort";
                  value = "high";
                }
              ];
            };
            textGenerationModelSelection = {
              instanceId = "claudeAgent";
              model = "claude-sonnet-5-6";
            };

            # --- [PROVIDERS]

            autoUpdateProviders = true;
            providerInstances = lib.mapAttrs (
              _: instance:
              instance
              // {
                enabled = true;
                usageAccess = "allowed";
              }
            ) instances;
            secretProviders.onepassword = {
              kind = "one_password";
              label = "1Password";
              config.account = secrets.account;
            };

            # --- [DEVICES]

            enableDeviceSupport = true;
            enableAgentDeviceAccess = true;
            deviceHosts =
              lib.attrValues hosts
              |> lib.filter (peer: peer.class == "darwin" && peer.name != host.name)
              |> map (peer: {
                kind = "ssh";
                id = peer.name;
                label = peer.name;
                target = peer.name;
              });
          }
          // lib.optionalAttrs host.homeManager {
            defaultProjectScripts = lib.mkDefault (
              [
                {
                  id = "setup";
                  name = "Setup";
                  command = setupCheckout pkgs.local.navgan.systemExecutable;
                  icon = "configure";
                  runOnWorktreeCreate = true;
                  async = true;
                }
              ]
              ++ lib.optional (host.sandboxes != null) {
                id = "release";
                name = "Release sandbox";
                command = "${pkgs.local.navgan.systemExecutable} release";
                icon = "configure";
                runOnWorktreeCreate = false;
                runOnSettle = true;
              }
            );
          }
          // lib.optionalAttrs (host.class != "darwin") {
            disabledAgentMcpServers = desktopMcpServers;
          }
        );
      };

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.role-agent-host =
      { config, ... }:
      {
        environment.etc."t3code/policy.json".source = config.local.t3.policy;
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      { config, pkgs, ... }:
      {
        system.activationScripts.postActivation.text = ''
          ${lib.getExe' pkgs.coreutils "install"} -D -m 0644 ${config.local.t3.policy} ${lib.escapeShellArg "/Library/Application Support/T3Code/policy.json"}
        '';
      };

    # --- [HOME_MANAGER] -----------------------------------------------------------------

    homeManager.dev =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host user;
        opnix = config.programs.onepassword-secrets;
        state = lib.escapeShellArg "${config.home.homeDirectory}/.t3";
        roots = map (name: "${host.devRoot}/${name}") (
          lib.attrNames (lib.filterAttrs (_: repository: repository.project) user.repositories)
        );
      in
      {

        # --- [DEFINITIONS]

        local.directories."755" = [ (dirOf opnix.templatePaths.t3) ];

        # --- [CONFIG_FILES]

        programs.onepassword-secrets = {
          secrets = lib.genAttrs' tokens (
            name: lib.nameValuePair (secretName name) { reference = secrets.refs.${name}.ref; }
          );
          templates.t3 = {
            path = "${config.home.homeDirectory}/.t3/service.env";
            mode = "0600";
            content = lib.concatMapAttrsStringSep "" (name: value: "${name}=${value}\n") (
              agentVariables
              // {
                inherit (config.home.sessionVariables) BASH_ENV;
                T3CODE_FEATURE_FLAGS = "secret_providers";
                T3CODE_LAN = "false";
                T3CODE_TAILSCALE_SERVE = "true";
                T3CODE_TELEMETRY_ENABLED = "false";
              }
              // lib.genAttrs tokens (name: opnix.placeholder.${secretName name})
            );
          };
        };

        # --- [ACTIVATION]

        local.activationStamps.t3Projects = {
          paths = [ "${config.home.homeDirectory}/.t3/userdata/environment-id" ];
          existPaths = roots;
        };
        home.activation.t3Projects = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
          t3=${state}/runtime/versions/$(${lib.getExe pkgs.jq} -r .serverVersion ${state}/userdata/server-runtime.json 2>/dev/null)/t3
          [[ -x $t3 ]] && "$t3" mcp url >/dev/null 2>&1 || exit 0
          ${lib.concatMapStringsSep "\n" (
            root:
            "[[ ! -d ${root} ]] || \"$t3\" thread list --project ${root} >/dev/null 2>&1 || run \"$t3\" project add ${root}"
          ) (map lib.escapeShellArg roots)}
        '';
      };
  };
}
