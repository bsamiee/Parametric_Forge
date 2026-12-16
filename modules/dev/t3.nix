{ modelGateway, ... }:
let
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
      hasGateway = modelGateway != null;

      # --- [ACCOUNTS] -------------------------------------------------------------------

      # Threads, model preferences and sign-ins follow the original instance IDs.
      accounts = {
        personal = {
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
        work.claudeAgent = "claudeAgent";
        info.claudeAgent = "claude_info";
        design.claudeAgent = "claude_design";
        construction.claudeAgent = "claude_construction";
        realty.claudeAgent = "claude_realty";
        colab.pi = "pi_colab";
      }
      // lib.optionalAttrs hasGateway {
        api = {
          claudeAgent = "claude_api";
          pi = "pi_api";
        };
      };
      displayNames = {
        personal = "Primary";
        work = "Group";
        api = "API credit";
      };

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
              api.launchArgs = "--models openai/*,google/*";
            }
            .${account};
        };
      };
      providerInstances =
        accounts
        |> lib.mapAttrsToList (
          account:
          lib.mapAttrs' (
            driver: id:
            lib.nameValuePair id (
              {
                inherit driver;
                displayName = displayNames.${account} or (lib.toSentenceCase account);
                usageAccess = "allowed";
              }
              // lib.optionalAttrs (account != (terminalAccounts.${driver} or null)) (drivers.${driver} account)
            )
          )
        )
        |> lib.foldl' lib.attrsets.unionOfDisjoint { };
      invalidIds = lib.filter (id: builtins.match "[a-zA-Z][a-zA-Z0-9_-]{0,63}" id == null) (
        lib.attrNames providerInstances
      );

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
      assertions = [
        {
          assertion = invalidIds == [ ];
          message = "t3: ${lib.concatStringsSep ", " invalidIds} break T3's instance ID pattern, a letter then at most 63 letters, digits, underscores or hyphens";
        }
      ];

      # --- [T3CODE] ---------------------------------------------------------------------

      programs.t3code = {
        enable = true;
        package = null;
        userSettings = {
          inherit providerInstances defaultModelSelection;
          environmentName = host.name;
          fallbackModelSelection = defaultModelSelection // {
            instanceId = accounts.behyadehto.codex;
          };
          worktreesDirectory = "${host.devRoot}/.worktrees/t3";
          defaultThreadEnvMode = "worktree";
          promptSuggestionsEnabled = false;
          usageHistoryRetentionDays = "unlimited";
          autoResumeLimitedThreads = true;
          autoUpdateProviders = true;
          backgroundCompactionEnabled = true;
          sidebarAutoSettleKeepPullRequests = true;
          snoozeLimitedThreads = true;
          threadGroupsEnabled = true;
          # A new worktree runs the setup of each flake it holds before the agent starts
          defaultProjectScripts = [
            {
              id = "setup";
              name = "Setup";
              command = ''sh -c 'for d in . */; do [ ! -e "$d/flake.nix" ] || (cd "$d" && nix run .#setup) || exit; done' '';
              icon = "configure";
              runOnWorktreeCreate = true;
              async = false;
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
          textGenerationModelSelection = {
            instanceId = "gateway";
            model = "gemini/gemini-3.8-flash";
          };
        }
        // lib.optionalAttrs (host.iosSimulator || deviceHosts != [ ]) { enableDeviceSupport = true; }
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
