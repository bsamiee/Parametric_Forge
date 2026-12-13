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
    connect-timeout = 5;
    stalled-download-timeout = 30;
    filetransfer-retry-attempts = 3;
    filetransfer-retry-max-delay = 5000;
    # CI publishes every host root and wrapper, so trivial derivations substitute in place of local or remote builds
    always-allow-substitutes = true;
    warn-dirty = false;
  };

  # Hosted workers realize the same agent binaries as workstations
  publicCaches = lib.attrValues config.local.network.caches |> lib.filter (cache: !cache.authRead);

  # Daemons without private cache credentials: CI runners and builder guests
  publicNixSettings = sharedNixSettings // {
    extra-substituters = map (cache: cache.url) publicCaches;
    extra-trusted-public-keys = map (cache: cache.publicKey) publicCaches;
  };

  # Darwin daemons and hosted macOS runners let derivations opt out of the sandbox
  darwinSettings.sandbox = "relaxed";

  # --- [PUBLISH] ------------------------------------------------------------------------

  # Post-build hook only queues outputs since a failing hook stops builds, and a drain job uploads until it succeeds
  publishQueue = "/nix/var/nix/publish";
  # R2 refuses a single PUT over 5 GiB, and the cache already holds a 5.06 GB NAR
  publishParams = "compression=zstd&multipart-upload=true";
  publisher =
    pkgs: nixConfig:
    let
      inherit (nixConfig.local.nix) secretFiles;
      inherit (nixConfig.local.site.network.caches) private;
    in
    {
      hook = pkgs.writeShellApplication {
        name = "nix-publish-enqueue";
        runtimeInputs = [ pkgs.coreutils ];
        text = ''
          mkdir -p ${publishQueue}
          printf '%s\n' "''${OUT_PATHS// /$'\n'}" >"${publishQueue}/.''${DRV_PATH##*/}"
          mv -f "${publishQueue}/.''${DRV_PATH##*/}" "${publishQueue}/''${DRV_PATH##*/}"
        '';
      };
      drain = pkgs.writeShellApplication {
        name = "nix-publish";
        runtimeInputs = [
          nixConfig.nix.package
          pkgs.coreutils
          pkgs.findutils
        ];
        runtimeEnv.AWS_SHARED_CREDENTIALS_FILE = secretFiles.awsCredentials;
        text = ''
          shopt -s nullglob
          [[ -r ${lib.escapeShellArg secretFiles.signingKey} ]] || { printf 'nix-publish: no signing key at %s\n' ${lib.escapeShellArg secretFiles.signingKey} >&2; exit 1; }
          batch=(${publishQueue}/[^.]*)
          (( ''${#batch[@]} )) || exit 0
          # Outputs collected after queueing leave the batch
          mapfile -t paths < <(sort -u -- "''${batch[@]}" | xargs -r ls -d -- 2>/dev/null)
          (( ! ''${#paths[@]} )) || nix copy --to ${lib.escapeShellArg "${private.store}&${publishParams}&secret-key=${secretFiles.signingKey}"} -- "''${paths[@]}"
          rm -f -- "''${batch[@]}"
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

  # --- [OUTPUTS] ------------------------------------------------------------------------

  _module.args = {
    # Patched Nix master for every daemon and guest, called from its recipe so a guest on plain nixpkgs builds the same derivation
    nixFor = pkgs: pkgs.callPackage config.local.manifest.recipes.nix { };
    inherit publicNixSettings;
  };

  flake.lib.ciNixConf = {
    base = publicNixSettings // {
      max-jobs = "auto";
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
    # Runners holding the cache credentials read this store and publish signed paths to it
    private = {
      inherit (config.local.network.caches.private) store url publicKey;
      publish = "${config.local.network.caches.private.store}&${publishParams}";
    };
  };

  # --- [GENERIC] ------------------------------------------------------------------------

  flake.modules.generic.base =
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
      # Guest launched by a fleet host builds through that host
      isVm = host.launchHost != null;
      isAgentSandbox = lib.elem "agent-sandbox" host.roles;
      # Home Manager workstation and sandbox roles consume llm-agents binaries
      hostCaches = lib.filterAttrs (
        _: cache:
        !cache.workstationOnly
        || (host.homeManager && (isAgentSandbox || lib.elem "workstation" host.roles))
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
          .url or null
        );
        secretFiles = mkDerived (lib.types.attrsOf lib.types.str) secretFiles;
        # Guests build through their host or not at all
        publish = mkDerived lib.types.bool (!isVm && !isAgentSandbox && hostCaches ? private) // {
          defaultText = lib.literalMD "whether the host is neither a guest nor an agent sandbox and reads the private cache";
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
        buildMachines = lib.optionals (!isVm && !isServer && !isAgentSandbox) (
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
        # Daemon signs private cache reads with these R2 credentials
        envVars.AWS_SHARED_CREDENTIALS_FILE = secretFiles.awsCredentials;
        settings = sharedNixSettings // {
          nix-path = config.nix.nixPath;
          use-xdg-base-directories = true;
          min-free = lib.mkDefault "10G";
          max-free = lib.mkDefault "30G";
          keep-outputs = lib.mkDefault ((!isServer && !isVm) || host.builder != null);
          max-jobs = host.jobs;
          # Each build may take every core the row grants, since concurrent heavy builds are rare
          cores = lib.mkIf (host.cores != null) host.cores;
          max-silent-time = 1800;
          builders-use-substitutes = true;
          warn-large-path-threshold = "64M";
          lint-url-literals = "warn";
          lint-short-path-literals = "warn";
          post-build-hook = lib.mkIf config.local.nix.publish (lib.getExe (publisher pkgs config).hook);
          substituters =
            lib.mapAttrsToList (_: cache: cache.url) hostCaches |> lib.remove config.local.nix.enrollmentCache;
          trusted-public-keys = lib.mapAttrsToList (_: cache: cache.publicKey) hostCaches;
        };
      };

      # Hard-linking at registration costs 1.9x the copy time on APFS and 15-25% on Btrfs, so deduplication runs as a scheduled pass
      config.nix.optimise.automatic = true;

      # --- [NH]

      # Scheduled collection keeps one generation per profile and drops stale result roots
      config.programs.nh = {
        enable = true;
        flake = lib.mkIf host.homeManager host.flakeRoot;
        clean.enable = true;
      };
      config.environment.variables = {
        NH_NO_CHECKS = "1";
      }
      // lib.optionalAttrs host.homeManager { NH_ELEVATION_STRATEGY = "passwordless"; };
    };

  # --- [DARWIN] -------------------------------------------------------------------------

  flake.modules.darwin.base =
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
      # Deduplication hashes the whole store, so launchd throttles it beside builds and the desktop
      config.launchd.daemons.nix-optimise.serviceConfig.ProcessType = "Background";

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
          StandardOutPath = "/var/log/nix-publish.log";
          StandardErrorPath = "/var/log/nix-publish.log";
        };
      };
      config.system.activationScripts.postActivation.text =
        lib.mkIf config.local.nix.publish "mkdir -p ${publishQueue}";
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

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
          buildLogRetention = "30d";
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
          settings.timeout = 14400;
        };
      };
  };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager = {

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
        commaPicker = pkgs.writeShellApplication {
          name = "comma-picker";
          text = ''
            [[ ! -t 2 || ''${TERM:-dumb} == dumb || -v CI || -v CLAUDECODE || -v CODEX_CI || -v CODEX_SANDBOX || -v AGENT || -v ANTIGRAVITY_AGENT ]] \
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
        # Each dirty tree state writes its own evaluation cache, which no later evaluation reads again
        local.redeploy.cleaners.nix-eval-cache.reap."\\.sqlite(-wal|-shm)?$" = {
          age = "14d";
          dirs = [ "${config.xdg.cacheHome}/nix/eval-cache-v6" ];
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
              experimental.options_file = {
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
              };
            };
          };
        };
      };
  };
}
