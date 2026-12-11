{
  inputs,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let

  # --- [SHARED_SETTINGS] ----------------------------------------------------------------

  # Pure JSON-serializable non-default values shared by generic.base and flake.lib.ciNixConf.base
  sharedNixSettings = {
    experimental-features = [
      "nix-command"
      "flakes"
      "pipe-operators"
      "blake3-hashes"
      "fetch-closure"
    ];
    flake-registry = "";
    http3 = true;
    http-connections = 50;
    max-substitution-jobs = 32;
    stalled-download-timeout = 30;
    narinfo-cache-negative-ttl = 60;
    # 24h cap bounds stale SQLite rows against 336h daily niks3 GC
    narinfo-cache-positive-ttl = 86400;
    # 1d cap propagates substituter priority changes without week-long cache lag
    narinfo-cache-meta-ttl = 86400;
    fallback = true;
    warn-dirty = false;
  };
  flakeInputNames =
    removeAttrs inputs [ "self" ] |> lib.filterAttrs (_: lib.isType "flake") |> lib.attrNames;
  # Upgrades Step A0's empty declarations stub, stripping self and flake-input /nix/store prefixes
  stripStorePrefix =
    p:
    let
      s = builtins.unsafeDiscardStringContext (toString p);
      m = builtins.match "/nix/store/[a-z0-9]{32}-[^/]+/(.*)" s;
    in
    if m == null then s else builtins.head m;
  relDeclarations = map stripStorePrefix;
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib.ciNixConf = {
    base = sharedNixSettings // {
      # CI-only: lets runners substitute pinned linkFarm/mkNakedShell/toplevel wrappers without fetching stdenv
      always-allow-substitutes = true;
      max-jobs = "auto";
      fsync-metadata = false;
      tarball-ttl = 604800;
      filetransfer-retry-attempts = 8;
      min-free = 2 * 1024 * 1024 * 1024;
      max-free = 6 * 1024 * 1024 * 1024;
    };
    strictEval = {
      allow-import-from-derivation = false;
      abort-on-warn = true;
      lint-url-literals = "fatal";
      lint-short-path-literals = "fatal";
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
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      isServer = lib.elem "server" host.roles;
      isVm = lib.any (lib.hasPrefix "vm-") host.modalities;
      isAgentSandbox = lib.elem "agent-sandbox" host.roles;
      hostCaches = lib.filterAttrs (
        _: cache: !(isServer && (cache.workstationOnly or false))
      ) network.caches;

      # --- [PATHS]

      secretDir = if host.homeManager then "${host.xdg.stateHome}/op" else "/run/secrets";
      secretFiles = {
        dir = secretDir;
        netrc = "${secretDir}/nix-netrc";
        tokens = "${secretDir}/nix-tokens.conf";
      };

      # --- [ANGRR_CONFIG]

      angrrRaw = (pkgs.formats.toml { }).generate "angrr-policy.toml" config.local.nix.angrr;
      # runCommand keeps angrrConfig substitutable across arches; --no-global-config blocks Darwin sandbox leaks
      angrrConfig = pkgs.runCommand "angrr-config.toml" { } ''
        ${lib.getExe pkgs.angrr} validate --no-global-config --config ${angrrRaw} > "$out"
      '';
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.nix = {
        secretFiles = mkDerived (lib.types.submodule {
          options = lib.genAttrs [
            "dir"
            "netrc"
            "tokens"
          ] (_: lib.mkOption { type = lib.types.str; });
        }) secretFiles;
        registryInputs = lib.mkOption {
          type = lib.types.listOf (lib.types.enum flakeInputNames);
          default = [ "nixpkgs" ];
        };
        angrr = lib.mkOption {
          inherit (pkgs.formats.toml { }) type;
          default = { };
        };
        angrrConfig = mkDerived lib.types.package angrrConfig;
        # internal/visible=false prevent self-recursion; hosts.nix identity sets defaultText on local.{host,user}
        optionsDoc = lib.mkOption {
          internal = true;
          visible = false;
          readOnly = true;
          type = lib.types.package;
          defaultText = lib.literalMD "generated JSON";
          default = pkgs.writeText "local-system-options.json" (
            (pkgs.nixosOptionsDoc {
              options = { inherit (options) local; };
              transformOptions = option: option // { declarations = relDeclarations option.declarations; };
            }).optionsNix
            |> builtins.toJSON
            |> builtins.unsafeDiscardStringContext
          );
        };
      };

      # --- [NIX]

      config.nix = {
        package = pkgs.nixVersions.latest;
        channel.enable = false;
        extraOptions = "!include ${secretFiles.tokens}";
        registry =
          removeAttrs inputs [ "self" ]
          |> lib.filterAttrs (n: v: lib.isType "flake" v && lib.elem n config.local.nix.registryInputs)
          |> lib.mapAttrs (_: flake: { inherit flake; })
          |> (
            reg:
            reg
            // lib.optionalAttrs (host.flakeRoot != null && (user.flakeAlias or null) != null) {
              ${user.flakeAlias}.to = {
                type = "path";
                path = host.flakeRoot;
              };
            }
          );
        # Tailnet ACL excludes tag:server -> tag:server SSH; VMs and agent sandboxes build locally
        buildMachines = lib.optionals (!isVm && !isServer && !isAgentSandbox) (
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: peer.builder != null)
          |> lib.mapAttrsToList (
            _: peer:
            {
              hostName = peer.fqdn;
              inherit (peer) sshUser;
              systems = [ peer.system ];
              protocol = "ssh-ng";
              inherit (peer.builder) maxJobs;
              supportedFeatures = lib.unique (
                peer.builder.features
                ++ lib.optionals (peer.class == "nixos") [
                  "nixos-test"
                  "uid-range"
                ]
              );
            }
            // lib.optionalAttrs ((peer.builder.speedFactor or null) != null) {
              inherit (peer.builder) speedFactor;
            }
          )
        );
        distributedBuilds = lib.mkDefault (config.nix.buildMachines != [ ]);
        settings = sharedNixSettings // {
          nix-path = config.nix.nixPath;
          use-xdg-base-directories = true;
          min-free = lib.mkDefault "10G";
          max-free = lib.mkDefault "30G";
          auto-optimise-store = true;
          keep-outputs = lib.mkDefault ((!isServer && !isVm) || host.builder != null);
          max-silent-time = 1800;
          builders-use-substitutes = true;
          keep-going = true;
          show-trace = true;
          log-lines = 100;
          trace-import-from-derivation = true;
          warn-large-path-threshold = "64M";
          lint-url-literals = "warn";
          lint-short-path-literals = "warn";
          substituters = lib.mapAttrsToList (_: cache: cache.url) hostCaches;
          trusted-public-keys = lib.mapAttrsToList (_: cache: cache.publicKey) hostCaches;
          netrc-file = secretFiles.netrc;
        };
      };

      # --- [ANGRR]

      config.local.nix.angrr =
        let
          tightDisk = isVm || isServer;
          systemRetention =
            if tightDisk then
              {
                keep-since = lib.mkDefault "3d";
                keep-latest-n = lib.mkDefault 3;
                keep-n-per-bucket = lib.mkDefault [
                  {
                    bucket-window = "7d";
                    bucket-amount = 2;
                  }
                ];
              }
            else
              {
                keep-since = lib.mkDefault "3d";
                keep-latest-n = lib.mkDefault 5;
                keep-n-per-bucket = lib.mkDefault [
                  {
                    bucket-window = "1d";
                    bucket-amount = 7;
                  }
                  {
                    bucket-window = "7d";
                    bucket-amount = 4;
                  }
                ];
              };
        in
        {
          temporary-root-policies = {
            result = {
              path-regex = lib.mkDefault "/result(-[^/]+)?$";
              period = lib.mkDefault "3d";
            };
            direnv = {
              path-regex = lib.mkDefault "/(\\.direnv|direnv/layouts)/";
              period = lib.mkDefault "14d";
            };
          };
          profile-policies = {
            system = {
              profile-paths = lib.mkDefault [ "/nix/var/nix/profiles/system" ];
              keep-current-system = lib.mkDefault true;
            }
            // systemRetention
            # /run/booted-system exists on Linux alone; angrr aborts on Darwin if enabled
            // lib.optionalAttrs (!isDarwin) { keep-booted-system = lib.mkDefault true; };
            user = {
              profile-paths = lib.mkDefault [
                "~/.local/state/nix/profiles/profile"
                "/nix/var/nix/profiles/per-user/root/profile"
              ];
              keep-since = lib.mkDefault "3d";
              keep-latest-n = lib.mkDefault 3;
              keep-n-per-bucket = lib.mkDefault [
                {
                  bucket-window = "7d";
                  bucket-amount = 2;
                }
              ];
            };
          };
        };
      config.environment.systemPackages = [ pkgs.angrr ];
      # Priority 900 beats nix-darwin write-text.nix mkDefault (1000) while yielding to NixOS services.angrr (100)
      config.environment.etc."angrr/config.toml".source = lib.mkOverride 900 angrrConfig;

      # --- [NH]

      config.programs.nh = {
        enable = true;
        flake = lib.mkIf host.homeManager host.flakeRoot;
      };
      # Wave A keeps local.env.systemEnv so sharedEnv and environment.variables stay intact; Wave B migrates to environment.variables
      config.local.env.systemEnv = {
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
    let

      # --- [PATHS]

      mountBin = "/usr/local/libexec/nix-store-mount";

      # --- [NIX_STORE_MOUNT]

      inherit (config.local.nix) storeUuid;
      hasNixStore = storeUuid != null;
      nixStoreMount = pkgs.writeText "nix-store-mount" ''
        #!/bin/sh
        set -eu
        [ ! -d /nix/store ] || exit 0
        uuid=${lib.escapeShellArg storeUuid}
        if [ ! -d /nix ]; then
          /usr/bin/grep -qE '^nix([[:space:]]|$)' /etc/synthetic.conf 2>/dev/null || printf 'nix\n' >>/etc/synthetic.conf
          /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t || true
        fi
        if /sbin/mount | /usr/bin/grep -qF ' on /Volumes/Nix Store '; then
          /usr/sbin/diskutil unmount force '/Volumes/Nix Store'
        fi
        if /usr/sbin/diskutil info "$uuid" | /usr/bin/grep -q 'Locked:.*Yes'; then
          /usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain \
            | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase
        fi
        /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,nodev,owners -mountPoint /nix "$uuid"
        # nobrowse drops the volume from the sidebar alone, and Finder still lists /nix at the disk root
        /usr/bin/chflags hidden /nix
        [ -d /nix/store ]
      '';
    in
    {

      # --- [OPTIONS]

      options.local.nix.storeUuid = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}"
        );
        default = null;
      };

      # --- [DAEMON]

      config.nix = {
        # Inherit upstream daemonProcessType ("Standard") so builds do not preempt foreground agents
        daemonIOLowPriority = true;
        settings = {
          trusted-users = [ "@admin" ];
          sandbox = "relaxed";
        };
      };

      # --- [STORE_VOLUME]

      # Wave A retains nixStoreMount + launchd.daemons.darwin-store; Wave B replaces atomically with local.darwin.volumes.nix-store
      config.system = lib.mkIf hasNixStore {
        build = { inherit nixStoreMount; };
        activationScripts.preActivation.text = ''
          /usr/bin/cmp -s ${nixStoreMount} ${mountBin} 2>/dev/null \
            || { /usr/bin/install -d -m 0755 -o root -g wheel ${dirOf mountBin} && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} ${mountBin}; }
        '';
      };
      config.launchd.daemons.darwin-store = lib.mkIf hasNixStore {
        serviceConfig =
          let
            log = "/var/log/nix-store-mount.log";
          in
          {
            KeepAlive.SuccessfulExit = false;
            ProgramArguments = [ mountBin ];
            StandardOutPath = log;
            StandardErrorPath = log;
          };
      };
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local.host) builder modalities;
        hasKvm =
          (builder != null && lib.elem "kvm" builder.features)
          || lib.elem "bare-metal" modalities
          || (config.virtualisation.vz.nestedVirtualization or false);
        gccArchFeatures = lib.optionals (pkgs.stdenv.hostPlatform ? gcc.arch) (
          [ "gccarch-${pkgs.stdenv.hostPlatform.gcc.arch}" ]
          ++ map (x: "gccarch-${x}") (
            lib.systems.architectures.inferiors.${pkgs.stdenv.hostPlatform.gcc.arch} or [ ]
          )
        );
        baseFeatures =
          if builder != null then
            builder.features
          else
            [
              "benchmark"
              "big-parallel"
            ];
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
            # NixOS merges kvm unconditionally; derive host-truthful features, keeping nixos-test/uid-range/gccarch-*
            system-features = lib.mkForce (
              lib.unique (
                baseFeatures
                ++ [
                  "nixos-test"
                  "uid-range"
                ]
                ++ lib.optional hasKvm "kvm"
                ++ gccArchFeatures
              )
            );
            max-jobs = lib.mkIf (builder != null) builder.maxJobs;
          };
        };
        # Upstream nix-daemon.service leaves Delegate= empty; cgroup controllers require true
        systemd.services.nix-daemon.serviceConfig = {
          Delegate = true;
          OOMScoreAdjust = lib.mkDefault 250;
        };
        services.angrr.configFile = config.local.nix.angrrConfig;
        # Disable upstream whole-$PWD angrr.sh injection; envs direnv touches $(direnv_layout_dir) alone
        programs.direnv.angrr.enable = false;
      };

    # --- [ROLE_SERVER]

    role-server =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        isBuilder = config.local.host.builder != null;
      in
      {
        nixpkgs.flake = {
          setFlakeRegistry = false;
          setNixPath = false;
        };
        environment.systemPackages = [ pkgs.dix ];
        nix = {
          registry = lib.mkForce { };
          daemonCPUSchedPolicy = "batch";
          daemonIOSchedClass = "idle";
          settings.timeout = lib.mkDefault 14400;
        };
        services = {
          angrr.enable = true;
          harmonia.gc = {
            enable = true;
            automatic = true;
            # Builders guard free space hourly without VACUUM WAL stalls; non-builders sweep weekly + compact DB
            dates = if isBuilder then "hourly" else "Sun 04:00";
            randomizedDelaySec = if isBuilder then "10m" else "30m";
            keepRecent = "1d";
            noVacuum = lib.mkIf isBuilder true;
            ensureFree = lib.mkIf isBuilder "20%";
          };
        };
        systemd.services = {
          angrr = {
            wantedBy = [ "harmonia-gc.service" ];
            before = [ "harmonia-gc.service" ];
          };
          harmonia-gc.serviceConfig = {
            CPUSchedulingPolicy = "batch";
            IOSchedulingClass = "idle";
            Restart = "on-failure";
          };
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
        zshOrder,
        ...
      }:
      let
        nixIndexPkgs = import inputs.nix-index-database { inherit pkgs; };
        commaPicker = pkgs.writeShellApplication {
          name = "comma-picker";
          text = ''
            if [[ -t 2 && ''${TERM:-dumb} != dumb && ! -v CI && ! -v CLAUDECODE && ! -v CODEX_CI && ! -v CODEX_SANDBOX && ! -v AGENT && ! -v ANTIGRAVITY_AGENT ]]; then
              exec ${lib.getExe config.programs.fzf.package} "$@"
            fi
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
          # Shares comma-with-db's 1.2 MiB small DB; priority 900 beats upstream mkDefault (1000) and yields to dev (100)
          nix-index = {
            package = lib.mkOverride 900 nixIndexPkgs.nix-index-with-small-db;
            symlinkToCacheHome = false;
          };
          nix-your-shell.enable = true;
          # Wave B (Phase 04) moves this fragment to local.zsh.deferred.nix-your-shell
          zsh.initContent = lib.mkOrder zshOrder.nixYourShell ''
            source ${nixYourShellInit}/init.zsh
          '';
        };
        # Wave B (Phase 04) migrates this task to local.redeploy.cleaners.nix-caches (tier = "deep")
        local.maintenance.tasks.nix-caches = ''
          (
            shopt -s nullglob
            nix_cache=${lib.escapeShellArg "${config.xdg.cacheHome}/nix"}
            [[ -d $nix_cache ]] || exit 0
            enable -f stat stat
            enable -f rm rm
            cutoff=$(( EPOCHSECONDS - 14 * 86400 ))
            declare -A st=()
            stale=()
            rc=0
            for db in "$nix_cache"/eval-cache-v*/*.sqlite; do
              newest=0
              for f in "$db" "$db-wal" "$db-shm"; do
                [[ -f $f ]] || continue
                if stat -A st -- "$f" 2>/dev/null && (( st[mtime] > newest )); then
                  newest=''${st[mtime]}
                fi
              done
              (( newest >= cutoff )) || stale+=("$db" "$db-wal" "$db-shm")
            done
            (( ''${#stale[@]} == 0 )) || rm -f -- "''${stale[@]}" || rc=$?
            # tarball-cache-v2 holds zero refs/commits (never run git gc or --bitmap); compact via multi-pack-index
            for dir in "$nix_cache"/tarball-cache-v*; do
              packs=("$dir"/objects/pack/*.pack)
              (( ''${#packs[@]} > 1 )) || continue
              ${lib.getExe pkgs.gitMinimal} -C "$dir" multi-pack-index write \
                && ${lib.getExe pkgs.gitMinimal} -C "$dir" multi-pack-index repack \
                && ${lib.getExe pkgs.gitMinimal} -C "$dir" multi-pack-index expire \
                || rc=$?
            done
            rm -rf -- "$nix_cache/tarball-cache" || rc=$?
            exit "$rc"
          ) || status=$?
        '';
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
      let
        nixIndexPkgs = import inputs.nix-index-database { inherit pkgs; };
      in
      {
        home.packages = [
          pkgs.deadnix
          pkgs.nix-diff
          pkgs.nix-tree
          pkgs.nix-update
          pkgs.nixd
          pkgs.nixf
          pkgs.nixfmt
          pkgs.nixpkgs-hammering
          pkgs.nurl
          pkgs.statix
        ];
        programs = {
          nix-index.package = nixIndexPkgs.nix-index-with-db;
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
                local-home = "${pkgs.writeText "local-home-options.json" (
                  (pkgs.nixosOptionsDoc {
                    options = { inherit (options) local; };
                    transformOptions =
                      option:
                      let
                        loc = lib.drop (lib.length options.home.username.loc - 2) option.loc;
                      in
                      option
                      // {
                        inherit loc;
                        name = lib.showOption loc;
                        declarations = relDeclarations option.declarations;
                      };
                  }).optionsNix
                  |> builtins.toJSON
                  |> builtins.unsafeDiscardStringContext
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
