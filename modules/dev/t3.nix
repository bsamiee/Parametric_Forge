{
  colabModel,
  colabSlots,
  lib,
  ...
}:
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
      # Labels for accounts whose sentence-case name reads otherwise
      displayNames = {
        personal = "Primary";
        work = "Group";
      };
      claudeHome = account: "${host.homeDir}/.claude-t3/${account}";
      signedIn = account: {
        seed.displayName = displayNames.${account} or (lib.toSentenceCase account);
      };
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
          };
          # The account the terminal keeps on ~/.claude runs there, and every other account in its own directory
          row = account: signedIn account // { config.homePath = claudeHome account; };
          families = {
            pattern = "^claude-(?<family>[a-z]+)-(?<version>[0-9]+(?:-[0-9]+)*)$";
            keep = [
              "fable"
              "opus"
            ];
          };
        };
        codex = {
          instances = {
            codex = "personal";
            codex_2 = "behyadehto";
          };
          # A shadow home keeps a T3 sign-in from revoking the terminal account selected by an account switcher.
          row =
            account:
            signedIn account
            // {
              config = {
                setupMode = "existing";
                shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
              };
            };
          families = {
            pattern = "^gpt-(?<version>[0-9]+(?:[.][0-9]+)*)-(?<family>[a-z]+)$";
            keep = [
              "astra"
              "sol"
            ];
          };
        };
        antigravity = {
          instances = {
            antigravity_personal = "personal";
            antigravity_behyadehto = "behyadehto";
            antigravity_asghar = "asghar";
          };
          row = signedIn;
        };
        pi = {
          # The original instance predates named slots. Its ID must survive changes in priority.
          instances = lib.genAttrs' colabSlots (
            slot: lib.nameValuePair ("pi_colab" + lib.optionalString (slot != "personal") "_${slot}") slot
          );
          row = slot: {
            config.binaryPath = piColab;
            environment = [
              {
                name = "GOOGLE_SLOT";
                value = slot;
              }
            ];
            seed.displayName = "Colab · ${lib.toSentenceCase slot}";
          };
        };
      };
      instances =
        drivers
        |> lib.mapAttrsToList (
          driver:
          { instances, row, ... }:
          lib.mapAttrs (
            _: subject:
            let
              declared = row subject;
              terminal = subject == (terminalAccounts.${driver} or null);
            in
            {
              # The account a thread runs as, which every run restores
              identity = {
                inherit driver;
              }
              // lib.optionalAttrs (!terminal) (removeAttrs declared [ "seed" ]);
              # Added with the instance and the owner's from then on
              seed = declared.seed // {
                usageAccess = "allowed";
              };
            }
            # Switching to the terminal home retires only our old path. Keep user-selected paths and logins.
            // lib.optionalAttrs terminal { retired = removeAttrs declared.config [ "setupMode" ]; }
          ) instances
        )
        |> lib.foldl' lib.attrsets.unionOfDisjoint { };
      invalidIds = lib.filter (id: builtins.match "[a-zA-Z][a-zA-Z0-9_-]{0,63}" id == null) (
        lib.attrNames instances
      );
    in
    {
      document = {
        inherit instances;
        models = {
          families = lib.mapAttrs (_: driver: driver.families or null) drivers;
          exact = lib.mapAttrs (_: _: colabModel) drivers.pi.instances;
        };
        # Seed missing settings once. Project overrides and model order remain editable.
        settings = {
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
        }
        // lib.genAttrs [
          "autoResumeLimitedThreads"
          "autoUpdateProviders"
          "backgroundCompactionEnabled"
          "enableAgentDeviceAccess"
          "enableDeviceSupport"
          "sidebarAutoSettleKeepPullRequests"
          "snoozeLimitedThreads"
          "threadGroupsEnabled"
        ] (_: true);
      };
      claudeHomes = map claudeHome (
        lib.remove (terminalAccounts.claudeAgent or null) (lib.attrValues drivers.claudeAgent.instances)
      );
      # T3 adopts the environment ID it finds, so saved environments and load-balancing weights outlast a reinstall
      environmentId = host.t3Environment;
      assertions = [
        {
          assertion = invalidIds == [ ];
          message = "t3: ${lib.concatStringsSep ", " invalidIds} break T3's instance ID pattern, a letter then at most 63 letters, digits, underscores or hyphens";
        }
      ];
    };

  # --- [RECONCILE] ----------------------------------------------------------------------

  reconcile =
    pkgs:
    {
      document,
      claudeHomes,
      environmentId,
      desktop ? false,
      ...
    }:
    let
      json = pkgs.formats.json { };
      # Previously seeded names stay absent after the user deletes them.
      seeded = json.generate "t3-seeded.json" {
        instances = lib.attrNames document.instances;
        settings = lib.attrNames document.settings;
      };
      # T3 Desktop stores only values that differ from its defaults, which local-only exposure and Serve port 443 are
      desktopSettings = pkgs.writeText "t3-desktop-settings.jq" ''
        input | . as $live | del(.serverExposureMode, .tailscaleServePort) | .tailscaleServeEnabled = true | select(. != $live)
      '';
    in
    pkgs.writeShellApplication {
      name = "t3-reconcile";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.jq
      ];
      text = ''
        shopt -s nullglob
        t3=$HOME/.t3
        ledger=$t3/forge-seeded.json
        staged=
        trap '[[ -z $staged ]] || rm -f -- "$staged"' EXIT
        mkdir -p "$t3/caches" "$t3/userdata"

        read_settings() {
          [[ -e $1 ]] || { printf '{}\n'; return; }
          cat -- "$1"
        }

        rewrite_settings() {
          local file=$1 target previous next current
          shift
          target=''${ realpath --canonicalize-missing -- "$file"; }
          previous=''${ read_settings "$target"; }
          next=''${ jq --null-input "$@" <<<"$previous"; }
          [[ -n $next ]] || return 0
          staged=''${ mktemp -- "$target.XXXXXX"; }
          printf '%s\n' "$next" >"$staged"
          [[ ! -e $target ]] || chmod --reference="$target" -- "$staged"
          current=''${ read_settings "$file"; }
          [[ $current == "$previous" && ''${ realpath --canonicalize-missing -- "$file"; } == "$target" ]] || {
            rm -f -- "$staged"
            exec "$0"
          }
          mv -T -- "$staged" "$target"
          staged=
        }

        ${lib.optionalString (environmentId != null) ''
          [[ -s $t3/userdata/environment-id ]] ||
            printf '%s\n' ${lib.escapeShellArg environmentId} >"$t3/userdata/environment-id"
        ''}
        # Seed missing links only. Existing account files, directories and links belong to the user.
        for home in ${lib.escapeShellArgs claudeHomes}; do
          mkdir -p "$home"
          for entry in CLAUDE.md settings.json skills agents commands plugins; do
            shared=$HOME/.claude/$entry
            link=$home/$entry
            [[ -e $shared && ! -e $link && ! -L $link ]] || continue
            ln -sT -- "$shared" "$link"
          done
        done

        last=$ledger
        [[ -f $ledger ]] || last=/dev/null
        rewrite_settings "$t3/userdata/settings.json" --slurpfile declared ${json.generate "t3-declared.json" document} \
          --slurpfile seeded "$last" --from-file ${./t3-reconcile.jq} - "$t3"/caches/*.json
        install -C -m 644 ${seeded} "$ledger"
        ${lib.optionalString desktop ''
          rewrite_settings "$t3/userdata/desktop-settings.json" --from-file ${desktopSettings}
        ''}
      '';
    };
in
{

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos.role-agent-host =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user t3;
      declaration = declarationFor {
        inherit host;
        piColab = "/run/current-system/sw/bin/pi-colab";
        # Lucky and Derby's terminals stay signed in as info on ~/.claude and as personal on ~/.codex
        terminalAccounts = {
          claudeAgent = "info";
          codex = "personal";
        };
      };
      # Ports Tailscale Funnel also accepts, in order of preference; T3's Serve route takes the first one no listener claims on every address
      servePort = lib.findFirst (port: !(config.local.ports ? ${toString port})) null t3.servePorts;
      # T3's installer and `t3 service install` fetch, unpack and register the runtime with these
      install = pkgs.writeShellApplication {
        name = "t3-install";
        runtimeInputs = [
          pkgs.bash
          pkgs.coreutils
          pkgs.curl
          pkgs.gnugrep
          pkgs.gnused
          pkgs.gnutar
          pkgs.gzip
          config.systemd.package
        ];
        text = ''
          [[ -x $HOME/.local/bin/t3 ]] || curl -fsSL https://t3.codes/install.sh | T3CODE_CHANNEL=nightly sh
          exec "$HOME/.local/bin/t3" service install
        '';
      };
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

      config.assertions = declaration.assertions ++ [
        {
          assertion = servePort != null;
          message = "t3: listeners claim every configured Serve port (${toString t3.servePorts})";
        }
      ];
      # T3's server listens here on loopback, and its Tailscale Serve route forwards to it
      config.local.ports.${toString t3.port} = "t3code";

      # --- [USER_SERVICES]

      config.systemd.user = {
        # T3 writes and repoints the unit under ~/.config, which a switch never restarts.
        # Its launcher reads this environment at each start beneath ~/.t3/service.env.
        # A Serve route T3 runs itself keeps the X-Forwarded-Proto its DPoP proofs and secure cookies read
        services.t3code = {
          overrideStrategy = "asDropin";
          # A PATH here would replace the manager's, which finds tailscale and the providers
          enableDefaultPath = false;
          # NixOS writes its global environment into each unit as store paths, which a launcher no switch restarts would keep past their generation
          environment = lib.mapAttrs (_: _: null) config.systemd.globalEnvironment // {
            T3CODE_PORT = toString config.local.servicePorts.t3code;
            T3CODE_TAILSCALE_SERVE = "true";
            T3CODE_TAILSCALE_SERVE_PORT = toString servePort;
            T3CODE_TELEMETRY_ENABLED = "false";
          };
        };
        services.t3-reconcile = {
          unitConfig.ConditionUser = user.username;
          description = "T3 Code provider instances, model visibility, settings seed and shared Claude configuration";
          # One provider check rewrites every cache, and each write starts a run the default start limit would refuse
          startLimitIntervalSec = 0;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe (reconcile pkgs declaration);
          };
        };
        # T3 rewrites each instance's cache at every provider check, where a changed sign-in or model catalog arrives
        paths.t3-reconcile = {
          wantedBy = [ "paths.target" ];
          unitConfig.ConditionUser = user.username;
          pathConfig.PathChanged = "%h/.t3/caches";
        };
        # A host without T3's unit takes the nightly from T3's installer once, after the reconcile wrote its environment ID.
        # T3's updater owns the runtime from then on
        services.t3-install = {
          description = "T3 Code runtime and user service";
          requires = [ "t3-reconcile.service" ];
          after = [ "t3-reconcile.service" ];
          unitConfig = {
            ConditionUser = user.username;
            ConditionPathExists = "!%h/.config/systemd/user/t3code.service";
          };
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe install;
            # The user manager starts ahead of the network on boot
            Restart = "on-failure";
            RestartSec = 30;
          };
        };
      };

      # --- [ACTIVATION]

      # Queued in the user manager, so a failed run fails its own unit and never the switch
      config.system.userActivationScripts.t3 = "${lib.getExe' config.systemd.package "systemctl"} --user start --no-block t3-reconcile.service t3-install.service";
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      t3 = "${config.home.homeDirectory}/.t3";
      declaration = declarationFor {
        inherit host;
        piColab = "${config.home.profileDirectory}/bin/pi-colab";
      };
    in
    {

      # --- [DEFINITIONS]

      inherit (declaration) assertions;

      # --- [ENVIRONMENT]

      # T3 Desktop holds no telemetry setting and reads the opt-out from the login shell
      home.sessionVariables.T3CODE_TELEMETRY_ENABLED = "false";

      # --- [LAUNCHD]

      # T3 Desktop owns its runtime and its Tailscale Serve route, and reads its settings document at start
      launchd.agents.t3-reconcile = {
        enable = true;
        config = {
          ProgramArguments = [ (lib.getExe (reconcile pkgs (declaration // { desktop = true; }))) ];
          RunAtLoad = true;
          WatchPaths = [
            "${t3}/caches"
            "${t3}/userdata/desktop-settings.json"
          ];
        };
      };
    };
}
