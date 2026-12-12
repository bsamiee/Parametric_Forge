{
  config,
  inputs,
  lib,
  mkDerived,
  siteOptions,
  ...
}:
let

  # --- [SHARED_SETTINGS] ----------------------------------------------------------------

  sharedNixSettings = {
    experimental-features = [
      "nix-command"
      "flakes"
      "pipe-operators"
    ];
    flake-registry = "";
    http3 = true;
    # Expire idle cache transfers promptly.
    stalled-download-timeout = 30;
    narinfo-cache-negative-ttl = 60;
    # Recheck cached path metadata daily as unpinned cache objects expire.
    narinfo-cache-positive-ttl = 86400;
    warn-dirty = false;
  };

  # Hosted workers realize the same agent binaries as the workstations.
  publicCaches = lib.attrValues config.local.network.caches |> lib.filter (cache: !cache.authRead);

  # --- [BUILD_FEATURES] -----------------------------------------------------------------

  buildFeatures =
    host:
    lib.unique (
      (host.builder.features or [
        "benchmark"
        "big-parallel"
      ]
      )
      ++ lib.optionals (host.class == "nixos") [
        "nixos-test"
        "uid-range"
      ]
    );

  # --- [REGISTRY] -----------------------------------------------------------------------

  registryFlakes = lib.filterAttrs (_: lib.isType "flake") (removeAttrs inputs [ "self" ]);

  # --- [OPTIONS_DOC] --------------------------------------------------------------------

  # Strip /nix/store/<hash>-<name>/ prefixes so option docs stay commit-invariant
  stripStorePrefix =
    p:
    let
      s = builtins.unsafeDiscardStringContext (toString p);
      m = builtins.match "/nix/store/[a-z0-9]{32}-[^/]+/(.*)" s;
    in
    if m == null then s else builtins.head m;
  relDeclarations = map stripStorePrefix;

  # --- [NIX_INDEX] ----------------------------------------------------------------------

  nixIndexFor = pkgs: import inputs.nix-index-database { inherit pkgs; };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.lib.ciNixConf = {
    base = sharedNixSettings // {
      # CI-only: lets runners substitute pinned linkFarm/mkNakedShell/toplevel wrappers without fetching stdenv
      always-allow-substitutes = true;
      extra-substituters = map (cache: cache.url) publicCaches;
      extra-trusted-public-keys = map (cache: cache.publicKey) publicCaches;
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
      # These Home Manager roles import the dev aspect that consumes llm-agents binaries.
      hostCaches = lib.filterAttrs (
        _: cache:
        !(cache.workstationOnly or false)
        || (host.homeManager && (isAgentSandbox || lib.elem "workstation" host.roles))
      ) network.caches;

      # --- [PATHS]

      secretDir = if host.homeManager then "${host.xdg.stateHome}/op" else "/run/secrets";
      secretFiles = {
        dir = secretDir;
        netrc = "${secretDir}/nix-netrc";
        tokens = "${secretDir}/nix-tokens.conf";
      };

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
          type = lib.types.listOf (lib.types.enum (lib.attrNames registryFlakes));
          default = [ "nixpkgs" ];
        };
        angrrConfig = mkDerived lib.types.path config.environment.etc."angrr/config.toml".source // {
          defaultText = lib.literalMD "the installed, validated Angrr configuration";
        };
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
        registry = lib.mkIf (!isServer) (
          lib.mapAttrs (_: flake: { inherit flake; }) (
            lib.getAttrs config.local.nix.registryInputs registryFlakes
          )
          // lib.optionalAttrs (host.flakeRoot != null && (user.flakeAlias or null) != null) {
            ${user.flakeAlias}.to = {
              type = "git";
              url = "file://${host.flakeRoot}";
            };
          }
        );
        # Tailnet ACL excludes tag:server -> tag:server SSH; VMs and agent sandboxes build locally
        buildMachines = lib.optionals (!isVm && !isServer && !isAgentSandbox) (
          removeAttrs hosts [ host.name ]
          |> lib.filterAttrs (_: peer: peer.builder != null)
          |> lib.mapAttrsToList (
            _: peer: {
              hostName = peer.fqdn;
              inherit (peer) sshUser;
              systems = [ peer.system ];
              protocol = "ssh-ng";
              inherit (peer.builder) maxJobs speedFactor;
              supportedFeatures = buildFeatures peer;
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
          defaults = lib.mapAttrs (_: lib.mkDefault);
          retention = {
            keep-since = "3d";
            keep-latest-n = 3;
            keep-n-per-bucket = [
              {
                bucket-window = "7d";
                bucket-amount = 2;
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
            flakenv = {
              path-regex = lib.mkDefault "/flakenv/(layouts/)?[^/]+/(gcroot(-[0-9]+-link)?$|inputs/)";
              period = lib.mkDefault "14d";
            };
          };
          profile-policies = {
            system = defaults (
              retention
              // {
                profile-paths = [ "/nix/var/nix/profiles/system" ];
                keep-current-system = true;
              }
              // lib.optionalAttrs (!isDarwin) { keep-booted-system = true; }
              // lib.optionalAttrs (!isVm && !isServer) {
                keep-latest-n = 5;
                keep-n-per-bucket = [
                  {
                    bucket-window = "1d";
                    bucket-amount = 7;
                  }
                  {
                    bucket-window = "7d";
                    bucket-amount = 4;
                  }
                ];
              }
            );
            user = defaults (
              retention
              // {
                profile-paths = [
                  "~/.local/state/nix/profiles/profile"
                  "/nix/var/nix/profiles/per-user/root/profile"
                ];
              }
            );
          };
        };

      # --- [NH]

      config.programs.nh = {
        enable = true;
        flake = lib.mkIf host.homeManager host.flakeRoot;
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
    let
      toml = pkgs.formats.toml { };
      angrrRaw = toml.generate "angrr-policy.toml" config.local.nix.angrr;
    in
    {

      # --- [OPTIONS]

      options.local.nix.storeUuid = lib.mkOption {
        type = lib.types.nullOr (
          lib.types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}"
        );
        default = null;
      };
      options.local.nix.angrr = lib.mkOption {
        inherit (toml) type;
        default = { };
      };

      # --- [ANGRR]

      config.environment.systemPackages = [ pkgs.angrr ];
      config.environment.etc."angrr/config.toml".source = pkgs.runCommand "angrr-config.toml" { } ''
        ${lib.getExe pkgs.angrr} validate --no-global-config --config ${angrrRaw} > "$out"
      '';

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

      config.local.darwin.volumes.nix-store = lib.mkIf (config.local.nix.storeUuid != null) {
        uuid = config.local.nix.storeUuid;
        mountPoint = "/nix";
        synthetic = "nix";
        nobrowse = true;
        hide = true;
        encrypted = {
          service = "Nix Store";
          account = "Nix Store";
        };
        sentinel = "/nix/store";
      };
    };

  # --- [NIXOS] --------------------------------------------------------------------------

  flake.modules.nixos = {

    # --- [BASE]

    base =
      {
        config,
        lib,
        options,
        ...
      }:
      let
        inherit (config.local) host;
        inherit (config.services) angrr;
        upstreamFeatures =
          (options.nix.settings.type.getSubOptions [
            "nix"
            "settings"
          ]).system-features.default;
      in
      {
        imports = [
          (lib.mkAliasOptionModule [ "local" "nix" "angrr" ] [ "services" "angrr" "settings" ])
        ];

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
            # NixOS adds kvm unconditionally. Keep its platform-derived CPU features.
            system-features = lib.mkForce (
              lib.unique (
                buildFeatures host
                ++ lib.filter (lib.hasPrefix "gccarch-") upstreamFeatures
                ++ lib.optional (config.virtualisation.vz.nestedVirtualization or false) "kvm"
              )
            );
            max-jobs = lib.mkIf (host.builder != null) host.builder.maxJobs;
          };
        };
        # Upstream nix-daemon.service leaves Delegate= empty; cgroup controllers require true
        systemd.services.nix-daemon.serviceConfig = {
          Delegate = true;
          OOMScoreAdjust = lib.mkDefault 250;
        };
        # The service installs its validated settings when enabled. Interactive cleanup also uses them.
        environment = lib.mkIf (!angrr.enable) {
          etc."angrr/config.toml".source = angrr.configFile;
          systemPackages = [ angrr.package ];
        };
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
        systemd.services.harmonia-gc = lib.mkIf config.services.harmonia.gc.enable {
          requires = [ "angrr.service" ];
          after = [ "angrr.service" ];
          serviceConfig = {
            CPUSchedulingPolicy = "batch";
            IOSchedulingClass = "idle";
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
        ...
      }:
      let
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
            package = lib.mkOverride 900 (nixIndexFor pkgs).nix-index-with-small-db;
            symlinkToCacheHome = false;
          };
          nix-your-shell.enable = true;
        };
        local.zsh.deferred.nix-your-shell = lib.hm.dag.entryAnywhere "source ${nixYourShellInit}/init.zsh";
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
          pkgs.nixpkgs-hammering
          pkgs.nurl
          pkgs.statix
        ];
        programs = {
          nix-index.package = (nixIndexFor pkgs).nix-index-with-db;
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
