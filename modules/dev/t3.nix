{ config, lib, ... }:
let
  inherit (config.local.google) slots;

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
      signedIn = configFor: id: account: {
        config = configFor id account;
        seed.displayName = displayNames.${account} or (lib.toSentenceCase account);
      };
      # Each driver's instance IDs name the account they sign in to, or for Pi the Colab slot they bill.
      # `row` gives the identity T3 launches an instance with and what its first seed adds.
      # `models` names the families whose newest slug stays visible, and a driver without it shows its whole catalog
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
          row = signedIn (
            _: account:
            lib.optionalAttrs (account != terminalAccounts.claudeAgent or null) {
              homePath = claudeHome account;
            }
          );
          models = {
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
          # The account the terminal keeps on ~/.codex runs there, and every other account on a shadow home holding its own sign-in.
          # A sign-out or sign-in T3 runs on ~/.codex revokes the account a switcher placed there
          row = signedIn (
            _: account:
            lib.optionalAttrs (account != terminalAccounts.codex or null) {
              setupMode = "existing";
              shadowHomePath = "${host.homeDir}/.codex-t3/${account}";
            }
          );
          models = {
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
          row = signedIn (_: _: { });
        };
        pi = {
          instances = {
            pi_colab = "personal";
            pi_colab_secondary = "secondary";
            pi_colab_tertiary = "tertiary";
          };
          row = _: slot: {
            config.binaryPath = piColab;
            environment = [
              {
                name = "GOOGLE_SLOT";
                value = slot;
              }
            ];
            seed.displayName = "Colab · ${lib.toSentenceCase slot}";
          };
          models = {
            pattern = "(?<family>deepseek)-v(?<version>.+)$";
            keep = [ "deepseek" ];
          };
        };
      };
      instances =
        drivers
        |> lib.mapAttrsToList (
          driver:
          { instances, row, ... }:
          lib.mapAttrs (
            id: subject:
            let
              declared = row id subject;
            in
            {
              # The account a thread runs as, which every run restores
              identity = {
                inherit driver;
              }
              // lib.filterAttrs (_: value: value != { }) (removeAttrs declared [ "seed" ]);
              # Added with the instance and the owner's from then on
              seed = declared.seed // {
                usageAccess = "allowed";
              };
            }
          ) instances
        )
        |> lib.foldl' lib.attrsets.unionOfDisjoint { };
      invalidIds = lib.filter (id: builtins.match "[a-zA-Z][a-zA-Z0-9_-]{0,63}" id == null) (
        lib.attrNames instances
      );
      unknownSlots = lib.filter (slot: !(slots.${slot}.colab or false)) (
        lib.attrValues drivers.pi.instances
      );
    in
    {
      document = {
        inherit instances;
        models = lib.mapAttrs (_: driver: driver.models or null) drivers;
        # Added where absent and the owner's from then on; projectSettingsOverrides and modelOrder stay T3's
        settings = {
          worktreesDirectory = "${host.devRoot}/.worktrees/t3";
          defaultThreadEnvMode = "worktree";
          # The reconcile moves the model to the newest slug of its family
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
      environmentId = (lib.importJSON ../hosts/identities.json).${host.name}.t3Environment or null;
      assertions = [
        {
          assertion = invalidIds == [ ];
          message = "t3: ${lib.concatStringsSep ", " invalidIds} break T3's instance ID pattern, a letter then at most 63 letters, digits, underscores or hyphens";
        }
        {
          assertion = unknownSlots == [ ];
          message = "t3: local.google.slots holds no Colab slot named ${lib.concatStringsSep ", " unknownSlots}";
        }
      ];
    };

  # --- [RECONCILE] ----------------------------------------------------------------------

  # One run brings ~/.t3 and the Claude account homes to the declaration and writes nothing once they hold it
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
      # The names a run declared, which the next run leaves out of its seed so an owner's deletion stays
      seeded = json.generate "t3-seeded.json" {
        instances = lib.attrNames document.instances;
        settings = lib.attrNames document.settings;
      };
      # T3 Desktop stores only values that differ from its defaults, which local-only exposure and Serve port 443 are
      desktopSettings = pkgs.writeText "t3-desktop-settings.jq" ''
        $live | del(.serverExposureMode, .tailscaleServePort) | .tailscaleServeEnabled = true | select(. != $live)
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
        mkdir -p "$t3/caches" "$t3/userdata"

        # Replaces a JSON document with what jq prints from it as $live, which is nothing once it holds the result
        rewrite() {
          local file=$1 live="{}" next staged
          shift
          [[ ! -f $file ]] || live=$(<"$file")
          next=''${ jq --null-input --argjson live "$live" "$@" </dev/null; }
          [[ -n $next ]] || return 0
          staged=''${ mktemp "$file.XXXXXX"; }
          printf '%s\n' "$next" >"$staged"
          # An app write since the read wins, and the run starts over from it
          [[ ''${ cat "$file" 2>/dev/null || echo "{}"; } == "$live" ]] || { rm "$staged"; exec "$0"; }
          mv "$staged" "$file"
        }

        ${lib.optionalString (environmentId != null) ''
          [[ -s $t3/userdata/environment-id ]] ||
            printf '%s\n' ${lib.escapeShellArg environmentId} >"$t3/userdata/environment-id"
        ''}
        # Each account home shares the terminal's instructions, settings, skills, agents, commands and plugins, and keeps its own sign-in and sessions
        for home in ${lib.escapeShellArgs claudeHomes}; do
          mkdir -p "$home"
          for entry in CLAUDE.md settings.json skills agents commands plugins; do
            shared=$HOME/.claude/$entry
            link=$home/$entry
            [[ -e $shared ]] || continue
            [[ ! -L $link || ''${ readlink "$link"; } != "$shared" ]] || continue
            # What an account kept there before the link joins the shared directory, which keeps its own copy of each name
            [[ -L $link || ! -d $link ]] || { cp -a --update=none "$link/." "$shared/"; rm -rf "$link"; }
            ln -sfn "$shared" "$link"
          done
        done

        last=$ledger
        [[ -f $ledger ]] || last=/dev/null
        rewrite "$t3/userdata/settings.json" --slurpfile declared ${json.generate "t3-declared.json" document} \
          --slurpfile seeded "$last" --from-file ${./t3-reconcile.jq} "$t3"/caches/*.json
        install -C -m 644 ${seeded} "$ledger"
        ${lib.optionalString desktop ''
          rewrite "$t3/userdata/desktop-settings.json" --from-file ${desktopSettings}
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
      inherit (config.local) host user;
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
      servePort = lib.findFirst (port: !(config.local.ports ? ${toString port})) null [
        443
        8443
        10000
      ];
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

      # --- [DEFINITIONS]

      assertions = declaration.assertions ++ [
        {
          assertion = servePort != null;
          message = "t3: a listener claims each of 443, 8443 and 10000 on every address, which leaves Tailscale Serve no port";
        }
      ];
      # T3's server listens here on loopback, and its Tailscale Serve route forwards to it
      local.ports."3773" = "t3code";

      # --- [USER_SERVICES]

      systemd.user = {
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
          wants = [ "t3-reconcile.service" ];
          after = [ "t3-reconcile.service" ];
          unitConfig.ConditionPathExists = "!%h/.config/systemd/user/t3code.service";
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
      system.userActivationScripts.t3 = "${lib.getExe' config.systemd.package "systemctl"} --user start --no-block t3-reconcile.service t3-install.service";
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
