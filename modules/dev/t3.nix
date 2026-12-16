{ lib, modelGateway, ... }:
let
  # --- [PROVIDERS] ----------------------------------------------------------------------

  # T3 keys threads, caches, model preferences and provider homes by instance ID, so each ID stays as T3 first wrote it
  declarationFor =
    {
      host,
      piColab,
      # The account each driver's terminal home stays signed in as, and none where an account switcher replaces that sign-in
      terminalAccounts ? { },
    }:
    let
      deviceHosts = lib.optional (host.iosSimulatorSsh != null) {
        kind = "ssh";
        id = host.iosSimulatorSsh;
        label = host.iosSimulatorSsh;
        target = host.iosSimulatorSsh;
      };
      # Labels for accounts whose sentence-case name reads otherwise
      displayNames = {
        personal = "Primary";
        work = "Group";
        api = "API credit";
      };
      accountName = account: displayNames.${account} or (lib.toSentenceCase account);
      # Instance IDs persist across account priority changes.
      drivers = {
        claudeAgent = {
          instances = {
            claudeAgent = "work";
            claude_info = "info";
            claude_personal = "personal";
            claude_behyadehto = "behyadehto";
            claude_asghar = "asghar";
            claude_design = "design";
            claude_construction = "construction";
            claude_realty = "realty";
          }
          // lib.optionalAttrs (modelGateway != null) { claude_api = "api"; };
          # The account the terminal keeps on ~/.claude runs there, and every other account in its own directory
          row =
            account:
            {
              config.homePath = "${host.homeDir}/.claude-t3/${account}";
            }
            # The gateway pays with the organizations' monthly API credit, which covers the Agent SDK T3 runs Claude through
            // lib.optionalAttrs (account == "api") {
              environment =
                lib.mapAttrsToList
                  (name: value: {
                    inherit name value;
                    sensitive = false;
                  })
                  {
                    ANTHROPIC_BASE_URL = "${modelGateway}/anthropic";
                    # Claude Code starts with any token, and the gateway puts the paying key in its place
                    ANTHROPIC_AUTH_TOKEN = "gateway";
                    ANTHROPIC_API_KEY = "";
                    # Claude Code turns tool search off for an address other than Anthropic's
                    ENABLE_TOOL_SEARCH = "true";
                  };
            };
        };
        codex = {
          instances = {
            codex = "personal";
            codex_2 = "behyadehto";
          };
          # A shadow home keeps a T3 sign-in from revoking the terminal account selected by an account switcher.
          row = account: {
            config = {
              setupMode = "existing";
              shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
            };
          };
        };
        antigravity = {
          instances = {
            antigravity_personal = "personal";
            antigravity_behyadehto = "behyadehto";
            antigravity_asghar = "asghar";
          };
          row = _: { };
        };
        pi = {
          # The launcher picks the paying account at each start
          instances.pi_colab = "colab";
          row = _: { config.binaryPath = piColab; };
        };
      };
      instances =
        drivers
        |> lib.mapAttrsToList (
          driver:
          {
            instances,
            row,
            name ? accountName,
          }:
          lib.mapAttrs (
            _: subject:
            {
              inherit driver;
              displayName = name subject;
              usageAccess = "allowed";
            }
            // lib.optionalAttrs (subject != terminalAccounts.${driver} or null) (row subject)
          ) instances
        )
        |> lib.foldl' lib.attrsets.unionOfDisjoint { };
      homes =
        driver: field:
        instances
        |> lib.filterAttrs (_: row: row.driver == driver && row ? config.${field})
        |> lib.mapAttrsToList (_: row: row.config.${field});
      invalidIds = lib.filter (id: builtins.match "[a-zA-Z][a-zA-Z0-9_-]{0,63}" id == null) (
        lib.attrNames instances
      );
    in
    {
      # The settings document a T3 home starts from; project overrides, model order and every later edit stay T3's
      settings = {
        providerInstances = instances;
        worktreesDirectory = "${host.devRoot}/.worktrees/t3";
        defaultThreadEnvMode = "worktree";
        defaultModelSelection = {
          instanceId = "codex";
          model = "gpt-6.3-astra";
          options = [
            {
              id = "reasoningEffort";
              value = "xhigh";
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
        idleCompaction = "onReturn";
        promptSuggestionsEnabled = false;
        # Claude deletes its own history after 30 days, and T3 keeps 92 unless told otherwise
        usageHistoryRetentionDays = "unlimited";
      }
      // lib.genAttrs [
        "autoResumeLimitedThreads"
        "autoUpdateProviders"
        "backgroundCompactionEnabled"
        "sidebarAutoSettleKeepPullRequests"
        "snoozeLimitedThreads"
        "threadGroupsEnabled"
      ] (_: true)
      // lib.optionalAttrs (host.iosSimulator || deviceHosts != [ ]) { enableDeviceSupport = true; }
      // lib.optionalAttrs (deviceHosts != [ ]) { inherit deviceHosts; };
      claudeHomes = homes "claudeAgent" "homePath";
      shadows = homes "codex" "shadowHomePath";
      # T3 adopts the environment ID it finds, so saved environments and load-balancing weights outlast a reinstall
      environmentId = host.t3Environment;
      assertions = [
        {
          assertion = invalidIds == [ ];
          message = "t3: ${lib.concatStringsSep ", " invalidIds} break T3's instance ID pattern, a letter then at most 63 letters, digits, underscores or hyphens";
        }
      ];
    };

  # --- [SEED] ---------------------------------------------------------------------------

  # T3 owns each file once it holds one, so a run fills only what is missing
  seed =
    pkgs:
    {
      settings,
      environmentId,
      claudeHomes,
      shadows,
      desktop ? false,
      ...
    }:
    let
      json = pkgs.formats.json { };
      files = {
        "settings.json" = json.generate "t3-settings.json" settings;
      }
      // lib.optionalAttrs (environmentId != null) {
        environment-id = pkgs.writeText "t3-environment-id" "${environmentId}\n";
      }
      # T3 Desktop stores only values that differ from its defaults, which local-only exposure and Serve port 443 are
      // lib.optionalAttrs desktop {
        "desktop-settings.json" = json.generate "t3-desktop-settings.json" {
          tailscaleServeEnabled = true;
        };
      };
    in
    pkgs.writeShellApplication {
      name = "t3-seed";
      runtimeInputs = [ pkgs.coreutils ];
      text = ''
        # T3 treats an empty file as an absent one
        fill() { [[ -s $2 ]] || install -D -m 600 -T -- "$1" "$2"; }
        # A file, directory or link already at the path stays
        link() { [[ -e $2 || -L $2 ]] || { mkdir -p -- "''${2%/*}"; ln -s -T -- "$1" "$2"; }; }

        ${lib.concatMapAttrsStringSep "\n" (
          name: source: "fill ${source} \"$HOME/.t3/userdata/\"${lib.escapeShellArg name}"
        ) files}
        ${lib.optionalString (!desktop) ''
          [[ ! -f $HOME/.codex/AGENTS.md ]] || for path in .claude/CLAUDE.md .gemini/AGENTS.md; do
            link "$HOME/.codex/AGENTS.md" "$HOME/$path"
          done
        ''}
        for home in ${lib.escapeShellArgs claudeHomes}; do
          for entry in CLAUDE.md settings.json skills agents commands plugins; do
            [[ ! -e $HOME/.claude/$entry ]] || link "$HOME/.claude/$entry" "$home/$entry"
          done
        done
        # Codex writes its one-time migration marker into each home it starts in, and T3 disables a shadow
        # instance holding its own copy of a shared entry (pingdotgg/t3code#5817). A link placed first stops Codex writing one
        ${lib.concatMapStringsSep "\n" (
          home: ''link "$HOME/.codex/.sandbox_migration" ${lib.escapeShellArg "${home}/.sandbox_migration"}''
        ) shadows}
      '';
    };

  # --- [HOME] ---------------------------------------------------------------------------

  homeFor =
    {
      desktop ? false,
      terminalAccounts ? { },
    }:
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      declaration = declarationFor {
        inherit (config.local) host;
        inherit terminalAccounts;
        piColab = "${config.home.profileDirectory}/bin/pi-colab";
      };
    in
    {
      inherit (declaration) assertions;
      # Account homes link ~/.claude entries, so the seed follows the settings Claude's own activation writes and precedes the units that read it
      home.activation.t3Seed =
        lib.hm.dag.entryBetween
          [ "reloadSystemd" ]
          [
            "writeBoundary"
            "claudeCodeSettings"
          ]
          ''
            run ${lib.getExe (seed pkgs (declaration // { inherit desktop; }))}
          '';
    };
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.role-agent-host =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) t3;
      # Ports Tailscale Funnel also accepts, in order of preference; T3's Serve route takes the first one no listener claims on every address
      servePort = lib.findFirst (port: !(config.local.ports ? ${toString port})) null t3.servePorts;
    in
    {
      # --- [OPTIONS]

      options.local.t3 = {
        port = lib.mkOption {
          type = lib.types.port;
          default = 3773;
          description = "Loopback port of the T3 user service.";
        };
        servePorts = lib.mkOption {
          type = lib.types.nonEmptyListOf lib.types.port;
          default = [
            443
            8443
            10000
          ];
          description = "Tailscale Serve HTTPS ports in preference order.";
        };
      };

      # --- [DEFINITIONS]

      config.assertions = [
        {
          assertion = servePort != null;
          message = "t3: listeners claim every configured Serve port (${toString t3.servePorts})";
        }
      ];
      # T3's server listens here on loopback, and its Tailscale Serve route forwards to it
      config.local.ports.${toString t3.port} = "t3code";

      # --- [MEMORY]

      # The settings `t3 service protect` writes into /etc, so the kernel reclaims from agents and kills them before T3's server
      config.systemd = {
        slices = {
          user.sliceConfig.MemoryLow = "2G";
          user- = {
            overrideStrategy = "asDropin";
            sliceConfig.MemoryLow = "2G";
          };
        };
        services."user@".serviceConfig = {
          MemoryLow = "2G";
          OOMScoreAdjust = -900;
        };
        user = {
          settings.Manager.DefaultOOMScoreAdjust = 200;
          slices.app.sliceConfig.MemoryLow = "1536M";
          units."init.scope" = {
            overrideStrategy = "asDropin";
            text = ''
              [Scope]
              MemoryLow=256M
            '';
          };
        };
      };

      # --- [USER_SERVICES]

      config.systemd.user = {
        # T3 writes and repoints the unit under ~/.config, which a switch never restarts.
        # Its launcher reads this environment at each start beneath ~/.t3/service.env.
        # A Serve route T3 runs itself keeps the X-Forwarded-Proto its DPoP proofs and secure cookies read
        services.t3code = {
          overrideStrategy = "asDropin";
          # A PATH here would replace the manager's, which finds tailscale and the providers
          enableDefaultPath = false;
          serviceConfig = {
            OOMScoreAdjust = -900;
            ManagedOOMPreference = "avoid";
          };
          # NixOS writes its global environment into each unit as store paths, which a launcher no switch restarts would keep past their generation
          environment = lib.mapAttrs (_: _: null) config.systemd.globalEnvironment // {
            T3CODE_PORT = toString config.local.servicePorts.t3code;
            T3CODE_TAILSCALE_SERVE = "true";
            T3CODE_TAILSCALE_SERVE_PORT = toString servePort;
            T3CODE_TELEMETRY_ENABLED = "false";
          };
        };
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {
    darwin = {
      imports = [ (homeFor { desktop = true; }) ];

      # --- [ENVIRONMENT]

      # T3 Desktop holds no telemetry setting and reads the opt-out from the login shell
      home.sessionVariables.T3CODE_TELEMETRY_ENABLED = "false";
    };

    role-agent-host =
      { lib, pkgs, ... }:
      {
        # Lucky and Derby's terminals stay signed in as info on ~/.claude and as personal on ~/.codex
        imports = [
          (homeFor {
            terminalAccounts = {
              claudeAgent = "info";
              codex = "personal";
            };
          })
        ];

        # --- [USER_SERVICES]

        # A host without T3's unit takes the nightly from T3's installer once, and T3's updater owns the runtime from then on
        systemd.user.services.t3-install = {
          Unit = {
            Description = "T3 Code runtime and user service";
            ConditionPathExists = "!%h/.config/systemd/user/t3code.service";
          };
          Service = {
            # A switch waits for the start alone, not for the download
            Type = "exec";
            # T3's installer and `t3 service install` fetch, unpack and register the runtime with these
            ExecStart = lib.getExe (
              pkgs.writeShellApplication {
                name = "t3-install";
                runtimeInputs = [
                  pkgs.bash
                  pkgs.coreutils
                  pkgs.curl
                  pkgs.gnugrep
                  pkgs.gnused
                  pkgs.gnutar
                  pkgs.gzip
                  pkgs.systemd
                ];
                text = ''
                  [[ -x $HOME/.local/bin/t3 ]] || curl -fsSL https://t3.codes/install.sh | T3CODE_CHANNEL=nightly sh
                  exec "$HOME/.local/bin/t3" service install
                '';
              }
            );
            # The user manager starts ahead of the network on boot
            Restart = "on-failure";
            RestartSec = 30;
          };
          Install.WantedBy = [ "default.target" ];
        };
      };
  };
}
