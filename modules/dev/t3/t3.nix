{ lib, ... }:
let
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
    colab.pi = "pi_colab";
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

      # --- [PROVIDERS] ------------------------------------------------------------------

      drivers = {
        claudeAgent = account: {
          config.homePath = "${host.homeDir}/.claude-t3/${account}";
        };
        codex = account: {
          config.shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
        };
        antigravity = _: {
          enabled = true;
          # The macOS keychain otherwise gives every profile the same sign-in.
          environment = [ (lib.nameValuePair "AGY_CLI_FORCE_FILE_TOKEN_STORAGE" "1") ];
        };
        pi = _: {
          enabled = true;
          config.binaryPath = "${config.home.profileDirectory}/bin/pi-colab";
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

      deviceHosts = lib.optional (host.iosSimulatorSsh != null) {
        id = host.iosSimulatorSsh;
        label = host.iosSimulatorSsh;
        target = host.iosSimulatorSsh;
      };

      # --- [ACCOUNT_HOMES] --------------------------------------------------------------

      claudeHomes =
        providerInstances
        |> lib.filterAttrs (_: instance: instance.driver == "claudeAgent" && instance ? config.homePath)
        |> lib.mapAttrsToList (_: instance: instance.config.homePath);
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
      # --- [T3CODE] ---------------------------------------------------------------------

      programs.t3code = {
        enable = true;
        package = null;
        clientSettings = lib.optionalAttrs (host.class == "darwin") {
          browserLinkTarget = "app";
          loadBalancingEnabled = true;
        };
        userSettings = {
          inherit providerInstances;
          environmentName = host.name;
          addProjectBaseDirectory = host.devRoot;
          worktreesDirectory = "${host.devRoot}/.worktrees/t3";
          defaultThreadEnvMode = "worktree";
          promptSuggestionsEnabled = false;
          usageHistoryRetentionDays = "unlimited";
          autoResumeLimitedThreads = true;
          autoUpdateProviders = true;
          backgroundCompactionEnabled = true;
          idleCompaction = "beforeCacheExpires";
          sidebarAutoSettleKeepPullRequests = true;
          snoozeLimitedThreads = true;
          threadGroupsEnabled = true;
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
              claudeHomes
              |> lib.concatMapStringsSep "\n" (
                home:
                lib.concatMapStrings (entry: ''
                  [[ ! -e $HOME/.claude/${entry} ]] || link_missing "$HOME/.claude/${entry}" ${lib.escapeShellArg "${home}/${entry}"}
                '') claudeEntries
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
