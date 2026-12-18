{
  config,
  inputs,
  lib,
  mkDerived,
  nixFor,
  sshAuthorizedKeys,
  siteOptions,
  ...
}:
let

  # --- [SHARED_SETTINGS] ----------------------------------------------------------------

  sharedNixSettings = {
    # Nix 2.35 made lazy source copying, async post-build hooks and parallel zstd uploads defaults, remaining experimental features lack a consumer
    experimental-features = [
      "nix-command"
      "flakes"
      "pipe-operators"
    ];
    flake-registry = "";
    http3 = true;
    # Failed derivation stops nothing else, and a cache that refuses, drops or stalls a transfer falls back to building within seconds
    keep-going = true;
    fallback = true;
    keep-build-log = false;
    always-allow-substitutes = true;
    download-buffer-size = 128 * 1024 * 1024;
    http-connections = 64;
    max-substitution-jobs = 32;
    narinfo-cache-negative-ttl = 60;
    connect-timeout = 5;
    filetransfer-retry-attempts = 3;
    filetransfer-retry-max-delay = 5000;
    max-silent-time = 1800;
    builders-use-substitutes = true;
    warn-dirty = false;
  };

  # Public caches shared by CI runners, builder guests, and hosts without workstation-only lookup latency
  publicCaches =
    lib.attrValues config.local.network.caches
    |> lib.filter (cache: !cache.authRead && !cache.workstationOnly);

  keyPrefix = key: "${builtins.head (lib.splitString ":" key)}:";
  skipKeyPrefixes = lib.unique (
    [ "cache.nixos.org-1:" ] ++ map (cache: keyPrefix cache.publicKey) publicCaches
  );

  # Daemons without private cache credentials: CI runners and builder guests
  publicNixSettings = sharedNixSettings // {
    extra-substituters = map (cache: cache.readUrl) publicCaches;
    extra-trusted-public-keys = map (cache: cache.publicKey) publicCaches;
  };

  # Darwin daemons and hosted macOS runners let derivations opt out of the sandbox
  darwinSettings.sandbox = "relaxed";

  # --- [PUBLISH] ------------------------------------------------------------------------

  # Post-build hook stages each queue file beside the watched directory and roots its outputs until the drain retires it
  publishHttpConnections = 16;
  publishQueue = "/nix/var/nix/publish";
  publishStaging = "${publishQueue}.staging";
  quarantineDir = "${publishQueue}-failed";
  excludePatterns = [
    "-activation-"
    "-darwin-system-"
    "-home-manager-generation$"
    "-etc$"
    "-unit-"
    "-X-Restart-Triggers"
    "-boot\\.json$"
    "-zsh-comp"
  ];
  publishRoots = "/nix/var/nix/gcroots/publish";
  publisher =
    pkgs: nixConfig:
    let
      inherit (nixConfig.local.nix) secretFiles;
      inherit (nixConfig.local.site.network.caches) private;
      writeTarget = "${private.writeStore}&secret-key=${secretFiles.signingKey}";
    in
    {
      hook = pkgs.writeShellApplication {
        name = "nix-publish-enqueue";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          shopt -s array_expand_once inherit_errexit
          enable ln mkdir
          drv=''${DRV_PATH##*/}
          read -ra outputs <<<"$OUT_PATHS"
          mkdir -p -- ${lib.escapeShellArg publishQueue} ${lib.escapeShellArg publishStaging} ${lib.escapeShellArg publishRoots}/"$drv"
          ln -sf -- "''${outputs[@]}" ${lib.escapeShellArg publishRoots}/"$drv"/
          printf '%s\n' "''${outputs[@]}" >${lib.escapeShellArg publishStaging}/"$drv"
          mv -f -- ${lib.escapeShellArg publishStaging}/"$drv" ${lib.escapeShellArg publishQueue}/"$drv"
        '';
      };
      drain = pkgs.writeShellApplication {
        name = "nix-publish";
        runtimeInputs = [
          nixConfig.nix.package
          pkgs.coreutils
          pkgs.jq
        ];
        runtimeEnv.AWS_SHARED_CREDENTIALS_FILE = secretFiles.awsCredentials;
        text = ''
          shopt -s array_expand_once inherit_errexit nullglob
          enable mkdir mktemp rm
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
          SECONDS=0
          [[ -r ${lib.escapeShellArg secretFiles.signingKey} ]] || { printf 'nix-publish: no signing key at %s\n' ${lib.escapeShellArg secretFiles.signingKey} >&2; exit 1; }
          batch=(${lib.escapeShellArg publishQueue}/[^.]*)
          (( ''${#batch[@]} )) || exit 0
          work=''${ mktemp -d; }
          trap 'rm -rf -- "$work"' EXIT

          # Queue files leave with their GC roots, uploaded or quarantined
          retire() { "$@" && rm -rf -- "''${batch[@]/#*\//${publishRoots}/}"; }
          quarantine() {
            mkdir -p -- ${lib.escapeShellArg quarantineDir}
            retire mv -f -- "''${batch[@]}" ${lib.escapeShellArg quarantineDir}/
            printf 'nix-publish: quarantined %d queue files (%s) to %s\n' "''${#batch[@]}" "$1" ${lib.escapeShellArg quarantineDir} >&2
          }

          # Queued outputs stay rooted, so every path the batch names is valid
          sort -u -- "''${batch[@]}" >"$work/paths"

          # Full closure (-r) puts eval-added source files in the unsigned candidate set
          nix path-info -r --json --json-format 1 --stdin <"$work/paths" >"$work/info.json" 2>"$work/err" || {
            rc=$?
            err=$(<"$work/err")
            printf '%s\n' "$err" >&2
            [[ ! $err =~ cannot[[:space:]]connect|connection[[:space:]]refused|daemon ]] || exit "$rc"
            quarantine "path-info exited $rc"
            exit 0
          }

          # A referrer of an excluded path would pull it back into the closure.
          jq -r \
            --argjson skip ${lib.escapeShellArg (builtins.toJSON skipKeyPrefixes)} \
            --argjson exclude ${lib.escapeShellArg (builtins.toJSON excludePatterns)} '
            [to_entries[] | select(.value != null)] as $entries
            | INDEX($entries[].key | . as $path | select(any($exclude[]; . as $pattern | $path | test($pattern))); .) as $seed
            | [$seed, $seed]
            | until(.[1] == {};
                .[0] as $ex
                | ([$entries[] | select($ex[.key] == null and any(.value.references[]?; $ex[.] != null)) | .key] | INDEX(.)) as $more
                | [$ex + $more, $more])
            | .[0] as $excluded
            | $entries[]
            | select($excluded[.key] == null)
            | select(any(.value.signatures[]?; startswith($skip[])) | not)
            | .key
          ' "$work/info.json" >"$work/candidates"

          # Nix queries the destination for missing paths and copies their references.
          [[ ! -s $work/candidates ]] || {
            nix copy --stdin \
              --option http-connections ${toString publishHttpConnections} \
              --option http3 false \
              --to ${lib.escapeShellArg writeTarget} <"$work/candidates" 2>"$work/err" || {
              rc=$?
              err=$(<"$work/err")
              printf '%s\n' "$err" >&2
              [[ $err =~ is[[:space:]]not[[:space:]]valid|no[[:space:]]substituter|is[[:space:]]not[[:space:]]in[[:space:]]the[[:space:]]Nix[[:space:]]store|does[[:space:]]not[[:space:]]exist|cannot[[:space:]]add[[:space:]].*[[:space:]]to[[:space:]]the[[:space:]]binary[[:space:]]cache ]] || exit "$rc"
              quarantine "permanent nix copy error ($rc)"
              exit 0
            }
            printf 'nix-publish: processed %d queue files in %ds\n' "''${#batch[@]}" "$SECONDS"
          }
          retire rm -f -- "''${batch[@]}"
        '';
      };
    };

  # --- [BUILD_FEATURES] -----------------------------------------------------------------

  # NixOS daemons run VM tests and builds holding a uid range
  nixosFeatures = [
    "nixos-test"
    "uid-range"
  ];

  # --- [NIX_INDEX] ----------------------------------------------------------------------

  nixIndexFor = pkgs: import inputs.nix-index-database { inherit pkgs; };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config._module.args = {
    # Upstream cache.nixos.org binary-cached Nix master for every daemon and guest (zero C++ builds)
    nixFor = pkgs: pkgs.nixVersions.git;
    inherit publicNixSettings;
  };

  config.flake.lib.ciNixConf = {
    base = publicNixSettings // {
      max-jobs = "auto";
      max-substitution-jobs = 64;
      narinfo-cache-negative-ttl = 0;
      min-free = 2 * 1024 * 1024 * 1024;
      max-free = 6 * 1024 * 1024 * 1024;
    };
    strictEval = {
      allow-import-from-derivation = false;
      abort-on-warn = true;
      lint-url-literals = "fatal";
      lint-short-path-literals = "fatal";
    };
    # Settings layered by the runner's RUNNER_OS
    runnerOs.macOS = darwinSettings;
    # Public read store plus authenticated write store for default-branch publishing
    private = {
      inherit (config.local.network.caches.private) readUrl writeStore;
      inherit publishHttpConnections;
    };
  };

  # --- [GENERIC] ------------------------------------------------------------------------

  config.flake.modules.generic.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.site) network hosts;
      isServer = lib.elem "server" host.roles;
      runsAgents = lib.elem "agent-host" host.roles;
      # Workstations and agent hosts consume llm-agents binaries
      hostCaches = lib.filterAttrs (
        _: cache:
        !cache.workstationOnly || runsAgents || (host.homeManager && lib.elem "workstation" host.roles)
      ) network.caches;

      # --- [PATHS]

      # opnix writes the daemon's credentials on a deployed host
      secretsRefresh = host.homeManager && !host.deploy;
      secretDir =
        {
          true = "${config.home-manager.users.${user.username}.xdg.stateHome}/op";
          false = "/run/secrets";
        }
        .${lib.boolToString secretsRefresh};
      secretFiles = {
        dir = secretDir;
        awsCredentials = "${secretDir}/nix-aws-credentials";
        signingKey = "${secretDir}/nix-cache-signing.key";
        tokens = "${secretDir}/nix-tokens.conf";
      };

    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.nix = {
        keepGenerations = lib.mkOption {
          type = lib.types.ints.positive;
          default = 1;
          description = "Generations to keep in the boot menu and during scheduled or manual nh cleanup.";
        };
        # Hosts whose secrets-refresh writes the daemon's credentials read the private cache from that file, so no daemon queries it without them
        enrollmentCache =
          mkDerived (lib.types.nullOr lib.types.str)
            {
              true = hostCaches.private.readUrl;
              false = null;
            }
            .${lib.boolToString (secretsRefresh && hostCaches.private.authRead)};
        secretFiles = mkDerived (lib.types.attrsOf lib.types.str) secretFiles;
        # A remote builder publishes what it builds for its peers whatever else it runs
        publish =
          mkDerived lib.types.bool (
            (host.builder != null || !runsAgents) && hostCaches.private.writeStore != null
          )
          // {
            defaultText = lib.literalMD "whether a host outside the agent role, unless it builds for peers, has a private write store";
          };
      };

      # --- [NIX]

      config.nix = {
        package = nixFor pkgs;
        channel.enable = false;
        extraOptions = "!include ${secretFiles.tokens}";
        # Upstream nixpkgs.flake.setFlakeRegistry registers nixpkgs beside this checkout
        registry = lib.optionalAttrs (!isServer) {
          platform.to = {
            type = "git";
            url = "file://${host.flakeRoot}";
          };
        };
        # Root's daemon uses the local host's user key for OpenSSH to remote builders.
        buildMachines =
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: peer.builder != null)
          |> lib.mapAttrsToList (
            _: peer: {
              hostName = peer.fqdn;
              sshUser = "nix-ssh";
              sshKey = host.keys.identityFile;
              systems = [ peer.system ];
              protocol = "ssh-ng";
              inherit (peer.builder) speedFactor;
              maxJobs = peer.jobs;
              supportedFeatures = peer.builder.features ++ lib.optionals (peer.class == "nixos") nixosFeatures;
            }
          );
        distributedBuilds = config.nix.buildMachines != [ ];
        # Daemon signs private cache reads only when an authenticated read store is configured
        envVars.AWS_SHARED_CREDENTIALS_FILE = lib.mkIf (lib.any (cache: cache.authRead) (
          lib.attrValues hostCaches
        )) secretFiles.awsCredentials;
        settings = sharedNixSettings // {
          nix-path = config.nix.nixPath;
          use-xdg-base-directories = true;
          min-free = lib.mkDefault "10G";
          max-free = lib.mkDefault "30G";
          max-jobs = host.jobs;
          # Each build may take every core the row grants, since concurrent heavy builds are rare
          cores = lib.mkIf (host.cores != null) host.cores;
          warn-large-path-threshold = "64M";
          lint-url-literals = "warn";
          lint-short-path-literals = "warn";
          post-build-hook = lib.mkIf config.local.nix.publish (lib.getExe (publisher pkgs config).hook);
          substituters =
            lib.mapAttrsToList (_: cache: cache.readUrl) hostCaches
            |> lib.remove config.local.nix.enrollmentCache;
          trusted-public-keys = lib.mapAttrsToList (_: cache: cache.publicKey) hostCaches;
        };
      };

      # --- [NH]

      # Hosts with Home Manager collect through `redeploy clean`, whose tool cleaners drop their roots first
      # GC chained with --optimise replaces independent nix-optimise so deduplication never hashes dead paths
      config.programs.nh = {
        enable = true;
        flake = lib.mkIf host.homeManager host.flakeRoot;
        clean = {
          enable = lib.mkDefault (!host.homeManager);
          extraArgs = "--keep ${toString config.local.nix.keepGenerations} --optimise";
        };
      };
      config.environment.variables = {
        NH_NO_CHECKS = "1";
      }
      // lib.optionalAttrs host.homeManager { NH_ELEVATION_STRATEGY = "passwordless"; };
    };

  # --- [DARWIN] -------------------------------------------------------------------------

  config.flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    {

      # --- [OPTIONS]

      options.local.nix.storeUuid = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}"
        );
        default = null;
      };

      # --- [DAEMON]

      config.nix.settings = darwinSettings // {
        trusted-users = [ "@admin" ];
      };

      # --- [STORE_VOLUME]

      # Boot daemon replaces the installer's darwin-store mount and runs before the store mounts, so it is POSIX sh over host binaries
      config.launchd.daemons.darwin-store = lib.mkIf (config.local.nix.storeUuid != null) {
        serviceConfig = {
          ProgramArguments = [
            "/bin/sh"
            "-c"
            ''
              set -eu
              uuid=${lib.toUpper config.local.nix.storeUuid}
              fail() { printf 'darwin-store: %s\n' "$*" >&2; exit 1; }
              field() { printf '%s\n' "$info" | /usr/bin/plutil -extract "$1" raw - 2>/dev/null || :; }
              mount_store() {
                [ -z "$current" ] || fail "$uuid already mounted at $current"
                [ -d /nix ] || fail "missing synthetic mount point /nix"
                [ "$(field Locked)" != true ] || /usr/bin/security find-generic-password -s "Nix Store" -a "Nix Store" -w /Library/Keychains/System.keychain |
                  /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
                /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,nodev,owners -mountPoint /nix "$uuid"
                info=$(/usr/sbin/diskutil info -plist /nix)
                [ "$(field VolumeUUID)" = "$uuid" ] || fail "expected $uuid at /nix"
              }
              info=$(/usr/sbin/diskutil info -plist "$uuid") || fail "APFS volume $uuid unavailable"
              current=$(field MountPoint)
              [ "$current" = /nix ] || mount_store
              /usr/bin/chflags hidden /nix
              [ -d /nix/store ] || fail "missing /nix/store"
            ''
          ];
          KeepAlive.SuccessfulExit = false;
          StandardErrorPath = "/var/log/darwin-store.log";
        };
      };

      # --- [LAUNCHD]

      # launchd starts the drain whenever the queue holds an entry and again until it empties
      config.launchd.daemons.nix-publish = lib.mkIf config.local.nix.publish {
        serviceConfig = {
          ProgramArguments = [ (lib.getExe (publisher pkgs config).drain) ];
          QueueDirectories = [ publishQueue ];
          ProcessType = "Background";
          ThrottleInterval = 30;
          ExitTimeOut = 120;
          StandardOutPath = "/var/log/nix-publish.log";
          StandardErrorPath = "/var/log/nix-publish.log";
        };
      };
      config.system.activationScripts.postActivation.text =
        lib.mkIf config.local.nix.publish "mkdir -p ${publishQueue} ${publishStaging} ${publishRoots}";
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  config.flake.modules.nixos = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        options,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;
        upstreamFeatures =
          (options.nix.settings.type.getSubOptions [
            "nix"
            "settings"
          ]).system-features.default;
      in
      {
        nix = {
          buildLogRetention = "1d";
          settings = {
            experimental-features = [
              "auto-allocate-uids"
              "cgroups"
            ];
            trusted-users = [ "@wheel" ];
            auto-allocate-uids = true;
            use-cgroups = true;
            # NixOS adds kvm unconditionally, so it stays only where a KVM module or nested virtualization backs /dev/kvm
            system-features = lib.mkForce (
              lib.unique (
                host.builder.features or (lib.remove "kvm" upstreamFeatures)
                ++ nixosFeatures
                ++ lib.filter (lib.hasPrefix "gccarch-") upstreamFeatures
                ++ lib.optional (
                  config.virtualisation.vz.nestedVirtualization or false
                  || lib.any (lib.flip lib.elem config.boot.kernelModules) [
                    "kvm-intel"
                    "kvm-amd"
                  ]
                ) "kvm"
              )
            );
          };
        };
        # OpenSSH restricts the trusted nix-ssh account to the daemon command.
        nix.sshServe = lib.mkIf (host.builder != null) {
          enable = true;
          protocol = "ssh-ng";
          trusted = true;
          keys = sshAuthorizedKeys config.local;
        };
        programs.nh.clean.dates = "daily";
        systemd.services.nh-clean.serviceConfig = lib.mkIf config.programs.nh.clean.enable {
          Nice = 19;
          CPUSchedulingPolicy = "idle";
          IOSchedulingClass = "idle";
        };
        # Nix creates its per-build cgroups below the service's delegated subtree
        systemd.services.nix-daemon.serviceConfig = {
          Delegate = true;
          OOMScoreAdjust = lib.mkDefault 250;
        };
        # Path unit starts the drain whenever the queue holds an entry and a failed upload retries
        systemd.paths.nix-publish = lib.mkIf config.local.nix.publish {
          wantedBy = [ "paths.target" ];
          pathConfig = {
            DirectoryNotEmpty = publishQueue;
            MakeDirectory = true;
          };
        };
        systemd.services.nix-publish = lib.mkIf config.local.nix.publish {
          after = [ "network-online.target" ];
          wants = [ "network-online.target" ];
          # A large build queues outputs faster than the default start limit allows, which would stop the path unit for good
          startLimitIntervalSec = 0;
          serviceConfig = {
            Type = "oneshot";
            ExecStart = lib.getExe (publisher pkgs config).drain;
            Restart = "on-failure";
            RestartSec = 30;
            Nice = 15;
            IOSchedulingClass = "idle";
          };
        };
      };

    # --- [ROLE_SERVER]

    role-server =
      { pkgs, ... }:
      {
        # nh diffs a remote switch on the target, which needs dix there
        environment.systemPackages = [ pkgs.dix ];
        nix = {
          daemonCPUSchedPolicy = "batch";
          daemonIOSchedClass = "idle";
          settings.timeout = 14400;
        };
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        pkgs,
        zshInit,
        ...
      }:
      let
        nonInteractiveCheck = lib.concatMapStringsSep " || " (
          v: "-v ${v}"
        ) config.local.shell.nonInteractiveEnvVars;
        commaPicker = pkgs.writeShellApplication {
          name = "comma-picker";
          text = ''
            shopt -s array_expand_once
            [[ ! -t 2 || ''${TERM:-dumb} == dumb${
              lib.optionalString (nonInteractiveCheck != "") " || ${nonInteractiveCheck}"
            } ]] \
              || exec ${lib.getExe config.programs.fzf.package} "$@"
            printf 'comma: multiple packages match (non-interactive):\n%s\n' "$(</dev/stdin)" >&2
            exit 1
          '';
        };
        nixYourShellInit = zshInit "nix-your-shell-init" { } ''
          ${lib.getExe config.programs.nix-your-shell.package} --absolute ${lib.escapeShellArg config.local.host.shell} > $out/init.zsh
        '';
      in
      {
        imports = [ inputs.nix-index-database.homeModules.nix-index ];
        home.packages = [
          pkgs.dix
          pkgs.rom
        ];
        home.sessionVariables.COMMA_PICKER = lib.getExe commaPicker;
        programs = {
          nix-index-database.comma.enable = true;
          # Shares comma-with-db's 1.2 MiB small DB; priority 900 beats upstream mkDefault (1000) and yields to the workstation (100)
          nix-index = {
            package = lib.mkOverride 900 (nixIndexFor pkgs).nix-index-with-small-db;
            symlinkToCacheHome = false;
          };
          nix-your-shell.enable = true;
        };
        local.zsh.deferred.nix-your-shell = lib.hm.dag.entryAnywhere "source ${nixYourShellInit}/init.zsh";
        # Eval caches grow per dirty tree state (1d), while bare tarball and git caches accumulate stale packs (7d)
        local.redeploy.cleaners.nix-cache.reap = {
          "\\.sqlite(-wal|-shm)?$" = {
            age = "1d";
            maxDepth = 2;
            dirs = [ "${config.xdg.cacheHome}/nix" ];
            when = "[[ \${path%/*} == */eval-cache-v* ]]";
          };
          "^tarball-cache-v[0-9]+$" = {
            age = "7d";
            dirs = [ "${config.xdg.cacheHome}/nix" ];
          };
          "." = {
            age = "7d";
            dirs = [ "${config.xdg.cacheHome}/nix/gitv3" ];
          };
        };
      };

    # --- [ROLE_WORKSTATION]

    # Library and header lookups serve recipe work, while agent hosts find commands in the small DB
    role-workstation =
      { pkgs, ... }:
      {
        programs.nix-index.package = (nixIndexFor pkgs).nix-index-with-db;
      };

    # --- [DEV]

    dev =
      { config, pkgs, ... }:
      {
        home.packages = [
          pkgs.deadnix
          pkgs.nix-diff
          pkgs.nix-tree
          pkgs.nix-update
          pkgs.nixd
          pkgs.nixf
          pkgs.nixfmt
          pkgs.nurl
          pkgs.statix
        ];
        programs = {
          nix-init = {
            enable = true;
            settings.access-tokens."github.com".command = [
              (lib.getExe config.programs.gh.package)
              "auth"
              "token"
            ];
          };
          nix-search-tv = {
            enable = true;
            settings = {
              indexes = [
                "nixpkgs"
                "home-manager"
                "nixos"
                "darwin"
                "noogle"
              ];
              enable_waiting_message = false;
            };
          };
        };
      };
  };
}
