{ lib, ... }:
let

  # --- [ACCOUNTS] -----------------------------------------------------------------------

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

  # --- [RETIRED_SETTINGS] ---------------------------------------------------------------

  retired.settings = [
    [ "defaultModelSelection" ]
    [ "defaultProjectScripts" ]
    [ "textGenerators" ]
    [ "textGenerationModelSelection" ]
    [ "environmentName" ]
    [
      "worktreeCleanup"
      "rules"
      "worktreeAfterDays"
    ]
    [
      "secretProviders"
      "onepassword"
      "label"
    ]
  ];

  homeFor =
    terminalAccounts:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host t3;

      # --- [PROVIDERS]

      drivers = {
        claudeAgent = account: {
          config.homePath = "${host.homeDir}/.claude-t3/${account}";
        };
        codex = account: {
          config.shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
        };
        antigravity = _: {
          enabled = true;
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

      # --- [SETTINGS]

      deviceHosts = lib.optional (host.iosSimulatorSsh != null) (
        lib.genAttrs [ "id" "label" "target" ] (_: host.iosSimulatorSsh)
      );

      # --- [RETIREMENT]

      leaves =
        value:
        if lib.isAttrs value && value != { } then
          lib.concatLists (lib.mapAttrsToList (key: child: map (path: [ key ] ++ path) (leaves child)) value)
        else
          [ [ ] ];
      retire =
        file: settings:
        pkgs.writeShellApplication {
          name = "t3-retire-${file}";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.jq
          ];
          text = ''
            shopt -s inherit_errexit
            file=${lib.escapeShellArg "${t3.userData}/${file}.json"}
            record=${lib.escapeShellArg "${config.xdg.stateHome}/t3code/${file}.json"}
            declared=${lib.escapeShellArg (builtins.toJSON (leaves settings))}
            previous=${lib.escapeShellArg (builtins.toJSON (retired.${file} or [ ]))}
            [[ ! -s $record ]] || previous=$(<"$record")
            [[ ! -s $file ]] || {
              current=''${ ${t3.reader} "$file" | jq -c .; }
              pruned=''${ jq -c --argjson previous "$previous" --argjson declared "$declared" '
                delpaths([$previous[] as $path | first(
                  range(1; ($path | length) + 1) as $depth | $path[:$depth]
                  | select(. as $owned | all($declared[]; .[:($owned | length)] != $owned))
                )] | unique)
              ' <<<"$current"; }
              [[ $pruned == "$current" ]] || {
                tmp=''${ mktemp "$file.XXXXXX"; }
                trap 'rm -f -- "$tmp"' EXIT
                printf '%s\n' "$pruned" >"$tmp"
                chmod --reference="$file" -- "$tmp"
                mv -fT -- "$tmp" "$file"
              }
            }
            mkdir -p -- "''${record%/*}"
            printf '%s\n' "$declared" >"$record"
          '';
        };
      managed = lib.filterAttrs (_: settings: settings != { }) {
        settings = config.programs.t3code.userSettings;
        client-settings = config.programs.t3code.clientSettings;
      };

      # --- [ACCOUNT_HOMES]

      claudeHomes =
        providerInstances
        |> lib.filterAttrs (_: instance: instance.driver == "claudeAgent" && instance ? config.homePath)
        |> lib.mapAttrsToList (_: instance: instance.config.homePath);
      claudeEntries = [
        "CLAUDE.md"
        "settings.json"
        "skills"
        "plugins"
      ];
    in
    {

      # --- [T3CODE]

      programs.t3code = {
        enable = true;
        package = null;
        clientSettings = lib.optionalAttrs (host.class == "darwin") {
          browserLinkTarget = "app";
          loadBalancingEnabled = true;
        };
        userSettings = {
          inherit providerInstances;
          addProjectBaseDirectory = host.devRoot;
          worktreesDirectory = "${host.devRoot}/.worktrees/t3";
          defaultThreadEnvMode = "worktree";
          promptSuggestionsEnabled = false;
          usageHistoryRetentionDays = "unlimited";
          autoResumeLimitedThreads = true;
          autoUpdateProviders = host.class == "darwin";
          backgroundCompactionEnabled = true;
          idleCompaction = "beforeCacheExpires";
          sidebarAutoSettleKeepPullRequests = true;
          snoozeLimitedThreads = true;
          threadGroupsEnabled = true;
          workflowsEnabled = true;
          worktreeCleanup = {
            mode = "custom";
            rules = {
              worktreeSettledAfterDays = 0;
              worktreeOnMerge = true;
              worktreeOnDelete = true;
              worktreeUnchanged = true;
            };
          };
          storageCleanup = lib.genAttrs [ "browserArtifactsAfterDays" "logsAfterDays" ] (_: 7);
          secretProviders.onepassword = {
            kind = "one_password";
            config.account = "my.1password.com";
          };
        }
        // lib.optionalAttrs (host.class == "darwin") {
          fastWorktreeCheckout = true;
        }
        // lib.optionalAttrs (lib.elem "agent-host" host.roles) {
          defaultAutoPull = true;
        }
        // lib.optionalAttrs (lib.elem "server" host.roles) {
          keepAwakeWhileAgentsWork = false;
        }
        // lib.optionalAttrs (host.iosSimulator || deviceHosts != [ ]) {
          enableDeviceSupport = true;
          enableAgentDeviceAccess = true;
        }
        // lib.optionalAttrs (deviceHosts != [ ]) { inherit deviceHosts; };
      };

      # --- [CONFIG_FILES]

      home.file =
        lib.cartesianProduct {
          home = claudeHomes;
          entry = claudeEntries;
        }
        |> map (
          { home, entry }:
          lib.nameValuePair "${home}/${entry}" {
            source = config.lib.file.mkOutOfStoreSymlink "${config.programs.claude-code.configDir}/${entry}";
            force = true;
          }
        )
        |> lib.listToAttrs;

      # --- [ACTIVATION]

      home.activation.t3RetiredSettings =
        lib.hm.dag.entryBetween
          [
            "t3codeSettingsActivation"
            "t3codeClientSettingsActivation"
          ]
          [ "linkGeneration" ]
          (
            lib.concatMapAttrsStringSep "\n" (
              file: settings: "run ${lib.getExe (retire file settings)}"
            ) managed
          );
    };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  local.secrets.signIns =
    accounts
    |> lib.filterAttrs (_: row: row ? antigravity)
    |> lib.mapAttrs' (
      account: row:
      lib.nameValuePair "T3_ANTIGRAVITY_OAUTH_${lib.toUpper account}" (
        cfg:
        "${cfg.local.t3.userData}/providers/antigravity/${builtins.hashString "sha256" row.antigravity}/antigravity-acp/antigravity-oauth-token"
      )
    );

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {
    darwin = homeFor { };
    role-agent-host = homeFor {
      claudeAgent = "info";
      codex = "personal";
    };
  };
}
