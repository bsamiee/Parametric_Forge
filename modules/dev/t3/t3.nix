{ lib, modelGateway, ... }:
let
  hasGateway = modelGateway != null;

  # --- [ACCOUNTS] -----------------------------------------------------------------------

  # Threads, model preferences and sign-ins follow the original instance IDs.
  accounts = {
    personal = {
      label = "Primary";
      codex = "codex";
      claudeAgent = "claude_personal";
      antigravity = "antigravity_personal";
    };
    behyadehto = {
      codex = "codex_2";
      claudeAgent = "claude_behyadehto";
      antigravity = "antigravity_behyadehto";
    };
    asghar = {
      claudeAgent = "claude_asghar";
      antigravity = "antigravity_asghar";
    };
    work = {
      label = "Group";
      claudeAgent = "claudeAgent";
    };
    info.claudeAgent = "claude_info";
    design.claudeAgent = "claude_design";
    construction.claudeAgent = "claude_construction";
    realty.claudeAgent = "claude_realty";
    # One entry for every Colab account: the launcher picks the one holding a fitting machine, then the fullest balance.
    colab.pi = "pi_colab";
  }
  // lib.optionalAttrs hasGateway {
    api = {
      label = "API credit";
      claudeAgent = "claude_api";
      pi = "pi_api";
    };
  };

  homeFor =
    terminalAccounts:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      # A checkout like its siblings: T3 joins a project across machines by its git remote.
      studio = "${host.devRoot}/Studio";

      # --- [PROVIDERS] ------------------------------------------------------------------

      drivers = {
        claudeAgent =
          account:
          {
            config.homePath = "${host.homeDir}/.claude-t3/${account}";
          }
          // lib.optionalAttrs (account == "api") {
            environment = lib.mapAttrsToList lib.nameValuePair {
              ANTHROPIC_BASE_URL = "${modelGateway}/anthropic";
              ANTHROPIC_API_KEY = "gateway";
              # Claude Code disables tool search on custom endpoints.
              ENABLE_TOOL_SEARCH = "true";
            };
          };
        codex = account: {
          config.shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
        };
        antigravity = _: {
          enabled = true;
          # The macOS keychain otherwise gives every profile the same sign-in.
          environment = [ (lib.nameValuePair "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" "1") ];
        };
        pi = account: {
          enabled = true;
          config =
            {
              colab.binaryPath = "${config.home.profileDirectory}/bin/pi-colab";
              api.launchArgs =
                config.programs.pi-coding-agent.models.providers
                |> lib.filterAttrs (_: provider: lib.hasPrefix "${modelGateway}/" provider.baseUrl)
                |> lib.attrNames
                |> lib.concatMapStringsSep "," (name: "${name}/*")
                |> (models: "--models ${models}");
            }
            .${account};
        };
      };
      providerInstances =
        accounts
        |> lib.mapAttrsToList (
          account: row:
          lib.mapAttrs' (
            driver: id:
            lib.nameValuePair id (
              {
                inherit driver;
                displayName = row.label or (lib.toSentenceCase account);
                usageAccess = "allowed";
              }
              // lib.optionalAttrs (account != (terminalAccounts.${driver} or null)) (drivers.${driver} account)
            )
          ) (removeAttrs row [ "label" ])
        )
        |> lib.foldl' lib.attrsets.unionOfDisjoint { };

      # --- [SETTINGS] -------------------------------------------------------------------

      defaultModelSelection = {
        instanceId = accounts.personal.codex;
        model = "gpt-6.3-astra";
        options = [
          {
            id = "reasoningEffort";
            value = "xhigh";
          }
        ];
      };
      deviceHosts = lib.optional (host.iosSimulatorSsh != null) {
        id = host.iosSimulatorSsh;
        label = host.iosSimulatorSsh;
        target = host.iosSimulatorSsh;
      };

      # --- [ACCOUNT_HOMES] --------------------------------------------------------------

      homes =
        driver: field:
        providerInstances
        |> lib.filterAttrs (_: instance: instance.driver == driver && instance ? config.${field})
        |> lib.mapAttrsToList (_: instance: instance.config.${field});
      claudeEntries = [
        "CLAUDE.md"
        "settings.json"
        "skills"
        "agents"
        "commands"
        "plugins"
      ];
    in
    {
      # --- [PACKAGES] -------------------------------------------------------------------

      # Enrollment asks the account owner once. A home switch must never replace a pending code.
      home.packages = [
        (pkgs.writeShellApplication {
          name = "t3-enroll";
          runtimeInputs = [ pkgs.fd ];
          text = ''
            cli="$HOME/.local/bin/t3"
            "$cli" connect --for "''${1:?Pass the verified T3 Connect email}"
            "$cli" connect publish
            # The project tracks every other checkout the host holds, so no file names them.
            mapfile -t tracked < <(fd -HI --exact-depth 2 --glob .git --exclude ${lib.escapeShellArg (baseNameOf studio)} --format $'--track\n{//}' ${lib.escapeShellArg host.devRoot})
            "$cli" project add ${lib.escapeShellArg studio} "''${tracked[@]}"
          '';
        })
      ];

      # --- [T3CODE] ---------------------------------------------------------------------

      programs.t3code = {
        enable = true;
        package = null;
        clientSettings = lib.optionalAttrs (host.class == "darwin") {
          browserLinkTarget = "app";
          loadBalancingEnabled = true;
        };
        userSettings = {
          inherit providerInstances defaultModelSelection;
          environmentName = host.name;
          # A new thread starts on the second Codex account once the first's usage window is spent.
          fallbackModelSelection = defaultModelSelection // {
            instanceId = accounts.behyadehto.codex;
          };
          addProjectBaseDirectory = host.devRoot;
          worktreesDirectory = "${host.devRoot}/.worktrees/t3";
          defaultThreadEnvMode = "worktree";
          promptSuggestionsEnabled = false;
          usageHistoryRetentionDays = "unlimited";
          autoResumeLimitedThreads = true;
          autoUpdateProviders = true;
          backgroundCompactionEnabled = true;
          # Idle Claude threads compact while their history is still cached, so a return resumes at once. T3 writes both keys.
          idleCompaction = "beforeCacheExpires";
          compactIdleThreads = true;
          sidebarAutoSettleKeepPullRequests = true;
          snoozeLimitedThreads = true;
          threadGroupsEnabled = true;
          # T3 lays out tracked repositories beside the Studio checkout. The agent starts while setup runs.
          defaultProjectScripts = [
            {
              id = "setup";
              name = "Setup";
              command = lib.concatStringsSep " " [
                ''case "$T3CODE_PROJECT_ROOT" in''
                "${lib.escapeShellArg studio})"
                "fd -HI -j 1 --exact-depth 2 -t f '^flake[.]nix$' .. -x env -C {//} nix run .#setup ;;"
                "*) [[ ! -f flake.nix ]] || nix run .#setup ;; esac"
              ];
              icon = "configure";
              runOnWorktreeCreate = true;
            }
          ];
          # Merged, deleted and unchanged threads give their worktrees back. Uncommitted work keeps one
          worktreeCleanup = {
            mode = "custom";
            rules = {
              worktreeAfterDays = null;
              worktreeOnMerge = true;
              worktreeOnDelete = true;
              worktreeUnchanged = true;
            };
          };
          # Rotated logs and browser captures last one week.
          storageCleanup = lib.genAttrs [ "browserArtifactsAfterDays" "logsAfterDays" ] (_: 7);
          # Credential fields and secret cards read 1Password through the service account, which ignores the sign-in address.
          secretProviders.onepassword = {
            kind = "one_password";
            label = "1Password";
            config.account = "my.1password.com";
          };
        }
        // lib.optionalAttrs (host.class == "darwin") {
          # New worktrees clone the project's cached checkout through APFS.
          fastWorktreeCheckout = true;
        }
        // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
          # Nobody edits a server's primary checkouts, which seed each worktree's caches
          defaultAutoPull = true;
        }
        // lib.optionalAttrs hasGateway {
          textGenerators.gateway = {
            kind = "openaiCompatible";
            label = "Gateway";
            baseUrl = "${modelGateway}/v1";
          };
          # A new worktree thread waits for its branch name, which a model without thinking returns fastest.
          textGenerationModelSelection = {
            instanceId = "gateway";
            model = "gemini/gemini-3.5-flash-lite";
          };
        }
        // lib.optionalAttrs (host.iosSimulator || deviceHosts != [ ]) {
          enableDeviceSupport = true;
          enableAgentDeviceAccess = true;
        }
        // lib.optionalAttrs (deviceHosts != [ ]) { inherit deviceHosts; };
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # The server can start new providers as soon as it sees the settings change.
      home.activation.t3Homes =
        lib.hm.dag.entryBetween
          [ "t3codeSettingsActivation" ]
          [
            "linkGeneration"
            "claudeCodeSettings"
          ]
          ''
            link_missing() {
              [[ -e $2 || -L $2 ]] || {
                run mkdir -p -- "''${2%/*}"
                run ln -sT -- "$1" "$2"
              }
            }
            ${lib.optionalString (host.class == "nixos") ''
              [[ ! -f $HOME/.codex/AGENTS.md ]] || {
                link_missing "$HOME/.codex/AGENTS.md" "$HOME/.claude/CLAUDE.md"
                link_missing "$HOME/.codex/AGENTS.md" "$HOME/.gemini/AGENTS.md"
              }
            ''}
            ${
              homes "claudeAgent" "homePath"
              |> lib.concatMapStringsSep "\n" (
                home:
                lib.concatMapStrings (entry: ''
                  [[ ! -e $HOME/.claude/${entry} ]] || link_missing "$HOME/.claude/${entry}" ${lib.escapeShellArg "${home}/${entry}"}
                '') claudeEntries
              )
            }
            # T3 rejects a shadow with its own copy of a shared marker (pingdotgg/t3code#5817).
            ${
              homes "codex" "shadowHomePath"
              |> lib.concatMapStringsSep "\n" (
                home:
                ''link_missing "$HOME/.codex/.sandbox_migration" ${lib.escapeShellArg "${home}/.sandbox_migration"}''
              )
            }
          '';

      # A reinstalled host keeps the ID its clients and peers already know.
      home.activation.t3Environment =
        lib.hm.dag.entryBetween [ "reloadSystemd" ] [ "t3codeSettingsActivation" ]
          (
            lib.optionalString (host.t3Environment != null) ''
              [[ -s $HOME/.t3/userdata/environment-id ]] || run install -Dm600 -T \
                ${pkgs.writeText "t3-environment-id" "${host.t3Environment}\n"} "$HOME/.t3/userdata/environment-id"
            ''
          );
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # T3 names each Antigravity profile by the SHA-256 of its instance ID.
  local.secrets.signIns =
    accounts
    |> lib.filterAttrs (_: row: row ? antigravity)
    |> lib.mapAttrs' (
      account: row:
      lib.nameValuePair "T3_ANTIGRAVITY_OAUTH_${lib.toUpper account}" (
        cfg:
        "${cfg.home.homeDirectory}/.t3/userdata/providers/antigravity/${builtins.hashString "sha256" row.antigravity}/antigravity-acp/antigravity-oauth-token"
      )
    );

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {
    darwin = homeFor { };
    # The servers keep these two accounts signed in under the terminal's own homes.
    role-agent-host = homeFor {
      claudeAgent = "info";
      codex = "personal";
    };
  };
}
