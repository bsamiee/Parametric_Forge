{
  config,
  inputs,
  lib,
  mkDerived,
  nixFor,
  self,
  sshAuthorizedKeys,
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
    keep-going = true;
    fallback = true;
    keep-build-log = false;
    always-allow-substitutes = true;
    download-buffer-size = 128 * 1024 * 1024;
    http-connections = 64;
    max-substitution-jobs = 32;
    narinfo-cache-negative-ttl = 60;
    narinfo-cache-positive-ttl = 3600;
    max-silent-time = 1800;
    builders-use-substitutes = true;
    warn-dirty = false;
  };

  publicCaches =
    lib.attrValues config.local.network.caches |> lib.filter (cache: !cache.workstationOnly);

  darwinSettings.sandbox = "relaxed";

  # --- [BUILD_FEATURES] -----------------------------------------------------------------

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
    nixFor = pkgs: pkgs.nixVersions.git;
    nhCleanArgs = lib.cli.toCommandLineGNU { } {
      keep = 0;
      optimise = true;
    };
  };

  config.flake.lib.ciNixConf = {
    base = sharedNixSettings // {
      extra-substituters = map (cache: cache.readUrl) publicCaches;
      extra-trusted-public-keys = map (cache: cache.publicKey) publicCaches;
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
    runnerOs.macOS = darwinSettings;
    private = {
      inherit (config.local.network.caches.private) readUrl;
      serverUrl = config.local.network.services.niks3.url;
    };
  };

  config.perSystem =
    { pkgs, ... }:
    {
      local.generatedFiles = lib.mapAttrs' (name: lib.nameValuePair ".github/actions/nix-env/${name}") {
        "versions.json" = (pkgs.formats.json { }).generate "versions.json" {
          nixConf = config.flake.lib.ciNixConf;
          nixpkgs = inputs.nixpkgs.rev;
        };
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
      hostCaches = lib.filterAttrs (
        _: cache:
        !cache.workstationOnly || runsAgents || (host.homeManager && lib.elem "workstation" host.roles)
      ) network.caches;

      # --- [PATHS]

      secretFiles = {
        tokens = "${
          if host.class == "darwin" then
            "${config.home-manager.users.${user.username}.xdg.stateHome}/secrets"
          else
            config.services.onepassword-secrets.outputDir
        }/nix-tokens.conf";
      };

    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.nix.secretFiles = mkDerived (lib.types.attrsOf lib.types.str) secretFiles;

      config.services.niks3-auto-upload = {
        enable = lib.mkDefault true;
        authTokenFile = lib.mkIf config.services.niks3-auto-upload.enable config.services.onepassword-secrets.secretPaths.niks3Token;
        serverUrl = network.services.niks3.url;
      };

      # --- [NIX]

      config.nix = {
        package = nixFor pkgs;
        channel.enable = false;
        extraOptions = "!include ${secretFiles.tokens}";
        registry = lib.optionalAttrs (!isServer) {
          platform.to = {
            type = "git";
            url = "file://${host.flakeRoot}";
          };
        };
        buildMachines =
          hosts
          |> lib.filterAttrs (_: peer: (peer.builder.speedFactor or 0) > (host.builder.speedFactor or 0))
          |> lib.mapAttrsToList (
            name: peer: {
              hostName = peer.fqdn;
              sshUser = "nix-ssh";
              sshKey = host.keys.identityFile;
              systems = [ peer.system ];
              inherit (self.nixosConfigurations.${name}.config.nix.sshServe) protocol;
              inherit (peer.builder) speedFactor;
              maxJobs = peer.jobs;
              supportedFeatures = peer.builder.features ++ lib.optionals (peer.class == "nixos") nixosFeatures;
            }
          );
        distributedBuilds = config.nix.buildMachines != [ ];
        settings = sharedNixSettings // {
          nix-path = config.nix.nixPath;
          use-xdg-base-directories = true;
          min-free = lib.mkDefault "10G";
          max-free = lib.mkDefault "30G";
          max-jobs = host.jobs;
          cores = lib.mkIf (host.cores != null) host.cores;
          warn-large-path-threshold = "64M";
          lint-url-literals = "warn";
          lint-short-path-literals = "warn";
          substituters = lib.mapAttrsToList (_: cache: cache.readUrl) hostCaches;
          trusted-public-keys = lib.mapAttrsToList (_: cache: cache.publicKey) hostCaches;
        };
      };

      # --- [NH]

      config.programs.nh = {
        enable = true;
        package = pkgs.local.nh;
        flake = lib.mkIf host.homeManager host.flakeRoot;
      };
      config.environment.variables = {
        NH_NO_CHECKS = "1";
        NH_NO_VALIDATE = "1";
        NIX_SSHOPTS = "-oControlPath=none";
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

      imports = [ inputs.niks3.darwinModules.niks3-auto-upload ];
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

      config.launchd.daemons.darwin-store = lib.mkIf (config.local.nix.storeUuid != null) {
        script = ''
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
        '';
        serviceConfig = {
          KeepAlive.SuccessfulExit = false;
          StandardErrorPath = "/var/log/darwin-store.log";
        };
      };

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
        imports = [ inputs.niks3.nixosModules.niks3-auto-upload ];
        nix = {
          settings = {
            experimental-features = [
              "auto-allocate-uids"
              "cgroups"
            ];
            trusted-users = [ "@wheel" ];
            auto-allocate-uids = true;
            use-cgroups = true;
            system-features = lib.mkForce (
              lib.unique (
                host.builder.features or (lib.remove "kvm" upstreamFeatures)
                ++ nixosFeatures
                ++ lib.filter (lib.hasPrefix "gccarch-") upstreamFeatures
                ++ lib.optional (lib.any (lib.flip lib.elem config.boot.kernelModules) [
                  "kvm-intel"
                  "kvm-amd"
                ]) "kvm"
              )
            );
          };
        };
        nix.sshServe = lib.mkIf (host.builder != null) {
          enable = true;
          protocol = "ssh-ng";
          trusted = true;
          keys = sshAuthorizedKeys config.local;
        };
        systemd.services.nix-daemon.serviceConfig = {
          Delegate = true;
          OOMScoreAdjust = lib.mkDefault 250;
        };
      };

    # --- [ROLE_SERVER]

    role-server =
      { pkgs, ... }:
      {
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
          nix-index = {
            package = lib.mkOverride 900 (nixIndexFor pkgs).nix-index-with-small-db;
            symlinkToCacheHome = false;
          };
          nix-your-shell.enable = true;
        };
        local.zsh.deferred.nix-your-shell = lib.hm.dag.entryAnywhere "source ${nixYourShellInit}/init.zsh";
      };

    # --- [ROLE_WORKSTATION]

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
