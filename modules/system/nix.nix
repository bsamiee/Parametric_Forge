{
  config,
  inputs,
  lib,
  mkDerived,
  nixFor,
  siteOptions,
  ...
}:
let

  inherit (lib) mkOption types;
  option = type: default: mkOption { inherit type default; };
  nixCfg = config.local.nix;
  inherit (nixCfg) transfer ci publish;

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
    # Live eval .drv index (~83 MiB) stays intact while dead outputs & old generations collect asynchronously; keep-outputs defaults to false
    keep-build-log = false;
    always-allow-substitutes = true;
    download-buffer-size = transfer.downloadBufferSize;
    http-connections = transfer.httpConnections;
    max-substitution-jobs = transfer.maxSubstitutionJobs;
    narinfo-cache-negative-ttl = transfer.narinfoCacheNegativeTtl;
    connect-timeout = transfer.connectTimeout;
    stalled-download-timeout = transfer.stalledDownloadTimeout;
    filetransfer-retry-attempts = transfer.retryAttempts;
    filetransfer-retry-max-delay = transfer.retryMaxDelay;
    max-silent-time = transfer.maxSilentTime;
    builders-use-substitutes = true;
    warn-dirty = false;
  };

  # Public caches shared by CI runners, builder guests, sandboxes, and hosts without workstation-only lookup latency
  publicCaches =
    lib.attrValues config.local.network.caches
    |> lib.filter (cache: !cache.authRead && !cache.workstationOnly);

  keyPrefix = key: "${builtins.head (lib.splitString ":" key)}:";
  defaultSkipKeyPrefixes = lib.unique (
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

  # Post-build hook stages queue files outside the watched directory and pins temporary GC roots until drain completes
  publishQueue = publish.queueDir;
  publishStaging = "${publish.queueDir}.staging";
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
          set -Eeuo pipefail
          shopt -s array_expand_once inherit_errexit nullglob
          enable ln mkdir
          drv=''${DRV_PATH##*/}
          mkdir -p -- ${lib.escapeShellArg publishQueue} ${lib.escapeShellArg publishStaging} ${lib.escapeShellArg publishRoots}/"$drv"
          idx=0
          for out_path in ''${OUT_PATHS-}; do
            [[ -e $out_path ]] || continue
            ln -sfn "$out_path" ${lib.escapeShellArg publishRoots}/"$drv/$idx" || :
            idx=$((idx + 1))
          done
          printf '%s\n' "''${OUT_PATHS// /$'\n'}" >${lib.escapeShellArg publishStaging}/"$drv"
          mv -f -- ${lib.escapeShellArg publishStaging}/"$drv" ${lib.escapeShellArg publishQueue}/"$drv"
        '';
      };
      drain = pkgs.writeShellApplication {
        name = "nix-publish";
        runtimeInputs = [
          nixConfig.nix.package
          pkgs.coreutils
          pkgs.curl
          pkgs.jq
        ];
        runtimeEnv.AWS_SHARED_CREDENTIALS_FILE = secretFiles.awsCredentials;
        text = ''
          set -Eeuo pipefail
          shopt -s array_expand_once bash_source_fullpath extglob inherit_errexit lastpipe nullglob varredir_close
          enable mkdir mktemp rm
          stopping=0
          trap 'stopping=1' TERM
          trap 'exit $((128 + BASH_TRAPSIG))' HUP INT
          SECONDS=0
          [[ -r ${lib.escapeShellArg secretFiles.signingKey} ]] || { printf 'nix-publish: no signing key at %s\n' ${lib.escapeShellArg secretFiles.signingKey} >&2; exit 1; }
          batch=(${lib.escapeShellArg publishQueue}/[^.]*)
          (( ''${#batch[@]} )) || exit 0

          work=""
          mktemp -d -v work >/dev/null
          trap 'rm -rf -- "$work"' EXIT

          drop_batch() {
            local f
            for f in "''${batch[@]}"; do
              rm -rf -- ${lib.escapeShellArg publishRoots}/"''${f##*/}"
            done
            rm -f -- "''${batch[@]}"
          }

          quarantine() {
            local f
            mkdir -p -- ${lib.escapeShellArg publish.quarantineDir}
            for f in "''${batch[@]}"; do
              rm -rf -- ${lib.escapeShellArg publishRoots}/"''${f##*/}"
            done
            mv -f -- "''${batch[@]}" ${lib.escapeShellArg publish.quarantineDir}/
            printf 'nix-publish: quarantined %d queue files (%s) to %s\n' "''${#batch[@]}" "$1" ${lib.escapeShellArg publish.quarantineDir} >&2
          }

          # Pure-Bash deduplication and existence check (eliminates sort -u fork)
          declare -A seen=()
          local_path=""
          for f in "''${batch[@]}"; do
            while IFS= read -r local_path; do
              [[ -n $local_path && -e $local_path ]] && seen[$local_path]=1
            done <"$f"
          done
          paths=("''${!seen[@]}")
          (( ''${#paths[@]} )) || { drop_batch; exit 0; }

          # Query full closure (-r) so eval-added source files enter the unsigned candidate set
          rc=0
          nix path-info -r --json --json-format 1 -- "''${paths[@]}" >"$work/info.json" 2>"$work/err" || rc=$?
          if (( rc )); then
            err=$(<"$work/err")
            printf '%s\n' "$err" >&2
            [[ $err =~ cannot[[:space:]]connect|connection[[:space:]]refused|daemon ]] && exit "$rc"
            quarantine "path-info exited $rc"
            exit 0
          fi

          # Single jq pass emits curl -K - config directly; lastpipe reads missing paths with zero awk fork
          jq -r \
            --arg base ${lib.escapeShellArg private.store} \
            --argjson skip ${lib.escapeShellArg (builtins.toJSON publish.skipKeyPrefixes)} \
            --argjson exclude ${lib.escapeShellArg (builtins.toJSON publish.excludePatterns)} '
            [to_entries[] | select(.value != null)] as $entries
            | ([$entries[] | select(.key as $k | any($exclude[]; $k | test(.))) | .key] | INDEX(.)) as $seed
            | [$seed, $seed]
            | until(.[1] == {};
                .[0] as $ex
                | ([$entries[] | select($ex[.key] == null and any(.value.references[]?; $ex[.] != null)) | .key] | INDEX(.)) as $more
                | [$ex + $more, $more])
            | .[0] as $excluded
            | [$entries[]
                | select($excluded[.key] == null)
                | select(any(.value.signatures[]?; . as $sig | any($skip[]; $sig | startswith(.))) | not)
                | .key]
            | to_entries[]
            | (select(.key > 0) | "next"),
              "url = \"\($base)/\(.value | ltrimstr("/nix/store/") | split("-")[0]).narinfo\"",
              "head",
              "output = \"/dev/null\"",
              "write-out = \"%{http_code}\\t\(.value)\\n\""
          ' "$work/info.json" >"$work/curl.cfg"

          missing=()
          if [[ -s $work/curl.cfg ]]; then
            while IFS=$'\t' read -r code path; do
              [[ $code == 200 ]] || missing+=("$path")
            done < <(curl -sS --parallel --parallel-max ${toString transfer.httpConnections} \
              --connect-timeout ${toString transfer.connectTimeout} -K "$work/curl.cfg")
            wait "$!"
          fi

          if (( ''${#missing[@]} )); then
            # On SIGTERM during an activation reload, leave batch queued cleanly rather than losing uploads
            (( ! stopping )) || exit 0
            rc=0
            nix copy --no-recursive \
              --option http-connections ${toString transfer.publishHttpConnections} \
              --option http3 false \
              --to ${lib.escapeShellArg writeTarget} -- "''${missing[@]}" 2>"$work/err" || rc=$?
            if (( rc )); then
              err=$(<"$work/err")
              printf '%s\n' "$err" >&2
              if (( stopping )) || [[ $err =~ interrupted[[:space:]]by[[:space:]]the[[:space:]]user ]]; then
                exit 0
              fi
              if [[ $err =~ is[[:space:]]not[[:space:]]valid|no[[:space:]]substituter|is[[:space:]]not[[:space:]]in[[:space:]]the[[:space:]]Nix[[:space:]]store|does[[:space:]]not[[:space:]]exist|cannot[[:space:]]add[[:space:]].*[[:space:]]to[[:space:]]the[[:space:]]binary[[:space:]]cache ]]; then
                quarantine "permanent nix copy error ($rc)"
                exit 0
              fi
              exit "$rc"
            fi
            mib=''${ jq -r '[.[$ARGS.positional[]].narSize // 0] | ((add // 0) / 1048576 * 10 | round / 10)' "$work/info.json" --args "''${missing[@]}"; }
            printf 'nix-publish: uploaded %d/%d paths (%s MiB) in %ds\n' "''${#missing[@]}" "''${#paths[@]}" "$mib" "$SECONDS"
          fi
          drop_batch
        '';
      };
    };

  # --- [BUILD_FEATURES] -----------------------------------------------------------------

  # NixOS daemons run VM tests and builds holding a uid range
  nixosFeatures = [
    "nixos-test"
    "uid-range"
  ];

  # --- [OPTIONS_DOC] --------------------------------------------------------------------

  # Strip /nix/store/<hash>-<name>/ prefixes so option docs stay commit-invariant
  stripStorePrefix =
    p:
    let
      s = builtins.unsafeDiscardStringContext (toString p);
      m = builtins.match "/nix/store/[a-z0-9]{32}-[^/]+/(.*)" s;
    in
    builtins.head (lib.defaultTo [ s ] m);

  renderOptionsDoc =
    pkgs: name: options: transform:
    pkgs.writeText name (
      (pkgs.nixosOptionsDoc {
        options = { inherit (options) local; };
        transformOptions =
          option: transform (option // { declarations = map stripStorePrefix option.declarations; });
      }).optionsNix
      |> builtins.toJSON
      |> builtins.unsafeDiscardStringContext
    );

  # --- [NIX_INDEX] ----------------------------------------------------------------------

  nixIndexFor = pkgs: import inputs.nix-index-database { inherit pkgs; };
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.nix = {
    transfer = {
      downloadBufferSize = option types.ints.positive (128 * 1024 * 1024);
      httpConnections = option types.ints.positive 64;
      publishHttpConnections = option types.ints.positive 16;
      maxSubstitutionJobs = option types.ints.positive 32;
      ciMaxSubstitutionJobs = option types.ints.positive 64;
      narinfoCacheNegativeTtl = option types.ints.unsigned 60;
      ciNarinfoCacheNegativeTtl = option types.ints.unsigned 0;
      connectTimeout = option types.ints.positive 5;
      stalledDownloadTimeout = option types.ints.positive 30;
      retryAttempts = option types.ints.positive 3;
      retryMaxDelay = option types.ints.positive 5000;
      maxSilentTime = option types.ints.positive 1800;
    };
    ci = {
      minFree = option types.ints.positive (2 * 1024 * 1024 * 1024);
      maxFree = option types.ints.positive (6 * 1024 * 1024 * 1024);
    };
    publish = {
      queueDir = option types.str "/nix/var/nix/publish";
      quarantineDir = option types.str "/nix/var/nix/publish-failed";
      skipKeyPrefixes = option (types.listOf types.str) defaultSkipKeyPrefixes;
      excludePatterns = option (types.listOf types.str) [
        "-activation-"
        "-darwin-system-"
        "-home-manager-generation$"
        "-etc$"
        "-unit-"
        "-X-Restart-Triggers"
        "-boot\\.json$"
        "-hm-"
        "-zsh-comp"
        "-cargo-package-"
      ];
    };
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config._module.args = {
    # Upstream cache.nixos.org binary-cached Nix master for every daemon and guest (zero C++ builds)
    nixFor = pkgs: pkgs.nixVersions.nixComponents_git.nix-everything;
    inherit publicNixSettings;
  };

  config.flake.lib.ciNixConf = {
    base = publicNixSettings // {
      max-jobs = "auto";
      max-substitution-jobs = transfer.ciMaxSubstitutionJobs;
      narinfo-cache-negative-ttl = transfer.ciNarinfoCacheNegativeTtl;
      min-free = ci.minFree;
      max-free = ci.maxFree;
    };
    strictEval = {
      allow-import-from-derivation = false;
      abort-on-warn = true;
      lint-url-literals = "fatal";
      lint-short-path-literals = "fatal";
    };
    # Settings layered by the runner's RUNNER_OS
    runnerOs.macOS = darwinSettings;
    # Public HTTP/3 read store plus authenticated write store for default-branch publishing
    private = {
      inherit (config.local.network.caches.private)
        store
        readUrl
        writeStore
        ;
      inherit (publish) skipKeyPrefixes;
      inherit (transfer) httpConnections publishHttpConnections connectTimeout;
    };
  };

  # --- [GENERIC] ------------------------------------------------------------------------

  config.flake.modules.generic.base =
    {
      config,
      lib,
      options,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.site) network hosts;
      isServer = lib.elem "server" host.roles;
      # Guest launched by a declared host builds through that host
      isVm = host.launchHost != null;
      runsAgents = lib.any (role: lib.elem role host.roles) [
        "agent-sandbox"
        "agent-host"
      ];
      # Workstations and agent hosts consume llm-agents binaries
      hostCaches = lib.filterAttrs (
        _: cache:
        !cache.workstationOnly || runsAgents || (host.homeManager && lib.elem "workstation" host.roles)
      ) network.caches;

      # --- [PATHS]

      secretDir =
        {
          true = "${config.home-manager.users.${user.username}.xdg.stateHome}/op";
          false = "/run/secrets";
        }
        .${lib.boolToString host.homeManager};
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
        # Home Manager hosts read the private cache from the file secrets-refresh writes with its credentials, so no daemon queries it without them
        enrollmentCache = mkDerived (lib.types.nullOr lib.types.str) (
          (lib.optionalAttrs (host.homeManager && (hostCaches.private.authRead or false)) hostCaches.private)
          .readUrl or null
        );
        secretFiles = mkDerived (lib.types.attrsOf lib.types.str) secretFiles;
        # Guests build through their host or not at all
        publish =
          mkDerived lib.types.bool (!isVm && !runsAgents && (hostCaches.private.writeStore or null) != null)
          // {
            defaultText = lib.literalMD "whether a host outside the guest and agent roles has a private write store";
          };
        # internal/visible=false prevent self-recursion; hosts.nix identity sets defaultText on local.{host,user}
        optionsDoc = lib.mkOption {
          internal = true;
          visible = false;
          readOnly = true;
          type = lib.types.package;
          defaultText = lib.literalMD "generated JSON";
          default = renderOptionsDoc pkgs "local-system-options.json" options lib.id;
        };
      };

      # --- [NIX]

      config.nix = {
        package = nixFor pkgs;
        channel.enable = false;
        extraOptions = "!include ${secretFiles.tokens}";
        # Upstream nixpkgs.flake.setFlakeRegistry registers nixpkgs beside this checkout
        registry.platform.to = lib.mkIf (!isServer) {
          type = "git";
          url = "file://${host.flakeRoot}";
        };
        # Tailnet ACL excludes tag:server -> tag:server SSH; VMs and agent sandboxes build locally
        buildMachines = lib.optionals (!isVm && !isServer && !runsAgents) (
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: peer.builder != null)
          |> lib.mapAttrsToList (
            _: peer: {
              hostName = peer.fqdn;
              sshUser = peer.user;
              systems = [ peer.system ];
              protocol = "ssh-ng";
              inherit (peer.builder) speedFactor;
              maxJobs = peer.jobs;
              supportedFeatures = peer.builder.features ++ lib.optionals (peer.class == "nixos") nixosFeatures;
            }
          )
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

      # Daily GC chained with --optimise replaces independent nix-optimise so deduplication never hashes dead paths
      config.programs.nh = {
        enable = true;
        flake = lib.mkIf host.homeManager host.flakeRoot;
        clean = {
          enable = lib.mkDefault true;
          extraArgs = "--optimise";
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
      # Daily GC+dedupe at 03:15; upstream nh.nix already sets LowPriorityIO, LowPriorityBackgroundIO, and ProcessType = "Background"
      config.programs.nh.clean.interval = [
        {
          Hour = 3;
          Minute = 15;
        }
      ];
      config.launchd.daemons.nh-clean = lib.mkIf config.programs.nh.clean.enable {
        script = lib.mkAfter ''
          _nix_cache=${lib.escapeShellArg "${config.local.host.homeDir}/.cache/nix"}
          [[ ! -d $_nix_cache ]] || {
            /usr/bin/find "$_nix_cache"/eval-cache-v* -maxdepth 1 -type f -name '*.sqlite*' -mtime +7 -delete 2>/dev/null || :
            /usr/bin/find "$_nix_cache"/tarball-cache-v* -maxdepth 1 -mtime +14 -delete 2>/dev/null || :
          }
        '';
        serviceConfig = {
          StandardOutPath = "/var/log/nh-clean.log";
          StandardErrorPath = "/var/log/nh-clean.log";
        };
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
        command = lib.getExe (publisher pkgs config).drain;
        serviceConfig = {
          Label = "${config.local.site.network.reverseDns}.nix-publish";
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
        nixpkgs.flake = {
          setFlakeRegistry = false;
          setNixPath = false;
        };
        nix = {
          daemonCPUSchedPolicy = "batch";
          daemonIOSchedClass = "idle";
          settings = {
            auto-optimise-store = true;
            timeout = 14400;
          };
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

    # Library and header lookups serve recipe work, while agent sandboxes find commands in the small DB
    role-workstation =
      { pkgs, ... }:
      {
        programs.nix-index.package = (nixIndexFor pkgs).nix-index-with-db;
      };

    # --- [DEV]

    dev =
      {
        config,
        lib,
        options,
        osConfig ? { },
        pkgs,
        ...
      }:
      {
        # Opt-in only: evaluating nixosOptionsDoc forces full option trees on every Home Manager switch
        options.local.nix.indexLocalOptions = lib.mkOption {
          type = lib.types.bool;
          default = false;
        };
        config = {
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
                experimental.options_file = lib.mkIf config.local.nix.indexLocalOptions (
                  {
                    local-home = "${renderOptionsDoc pkgs "local-home-options.json" options (
                      option:
                      let
                        loc = lib.drop (lib.length options.home.username.loc - 2) option.loc;
                      in
                      option
                      // {
                        inherit loc;
                        name = lib.showOption loc;
                      }
                    )}";
                  }
                  // lib.optionalAttrs (osConfig ? local.nix.optionsDoc) {
                    local-system = "${osConfig.local.nix.optionsDoc}";
                  }
                );
              };
            };
          };
        };
      };
  };
}
