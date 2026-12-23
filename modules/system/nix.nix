{
  config,
  deployUser,
  inputs,
  lib,
  mkDerived,
  nixFor,
  self,
  sshAuthorizedKeys,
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

  # --- [PUBLICATION] --------------------------------------------------------------------

  largePath = 64 * 1024 * 1024;
  publishable = ''
    def publishable:
      (.env + .structuredAttrs) as $attrs
      | first(
          ($attrs.allowSubstitutes | values | IN("1", true)),
          (any(.outputs[]; .hash) or ($attrs.preferLocalBuild | IN("1", true) | not))
        );
  '';

  # --- [NIX_INDEX] ----------------------------------------------------------------------

  nixIndexFor = pkgs: import inputs.nix-index-database { inherit pkgs; };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config._module.args = {
    inherit publishable;
    nixFor = pkgs: pkgs.nixVersions.git;
  };

  config.flake.lib.ciNixConf = {
    base = sharedNixSettings // {
      extra-substituters = lib.catAttrs "readUrl" publicCaches;
      extra-trusted-public-keys = lib.catAttrs "publicKey" publicCaches;
      max-jobs = "auto";
      max-substitution-jobs = 64;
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
          packages = lib.genAttrs config.systems (
            system: builtins.unsafeDiscardStringContext (nixFor inputs.nixpkgs.legacyPackages.${system}).outPath
          );
        };
      };
      packages = lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
        nix-bootstrap =
          let
            nix = nixFor pkgs;
          in
          pkgs.runCommand "nix-bootstrap.tar.xz"
            {
              closure = pkgs.closureInfo { rootPaths = [ nix ]; };
              meta.description = "Fleet Nix with its registration, unpacked into an empty /nix";
            }
            ''
              mkdir -p var/nix/gcroots
              ln -s ${nix} var/nix/gcroots/nix
              mapfile -t paths <"$closure/store-paths"
              tar --create --sort=name --mtime=@1 --owner=0 --group=0 --numeric-owner --hard-dereference \
                --directory="$closure" registration --directory="$PWD" var --directory=/nix "''${paths[@]#/nix/}" |
                xz --threads=0 >"$out"
            '';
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
      upload = config.services.niks3-auto-upload;
      publishOutputs = pkgs.writeShellApplication {
        name = "publish-outputs";
        bashOptions = [ "nounset" ];
        runtimeInputs = [
          config.nix.package
          pkgs.jq
          upload.package
        ];
        text = ''
          [[ -e $DRV_PATH ]] || {
            OUT_PATHS=$(nix path-info --stdin --json --json-format 1 <<<"''${OUT_PATHS// /$'\n'}" |
              jq -r '[to_entries[] | select(.value.narSize >= ${toString largePath}).key] | join(" ")')
            printf 'publish-outputs: %s is not in this store, queueing its large outputs alone: %s\n' "$DRV_PATH" "''${OUT_PATHS:-none}" >&2
            DRV_PATH=""
          }
          [[ -z $DRV_PATH || $(nix derivation show "$DRV_PATH" | jq ${lib.escapeShellArg "${publishable} .derivations[] | publishable"}) != false ]] || exit 0
          exec niks3-hook send --socket ${lib.escapeShellArg upload.socketPath}
        '';
      };
      hostCaches =
        lib.attrValues network.caches |> lib.filter (cache: host.homeManager || !cache.workstationOnly);
    in
    {

      # --- [OPTIONS]

      options.local.nix.tokenFile = mkDerived lib.types.str "${
        {
          darwin = "${config.home-manager.users.${user.username}.xdg.stateHome}/secrets";
          nixos = config.services.onepassword-secrets.outputDir;
        }
        .${host.class}
      }/nix-tokens.conf";

      # --- [CACHE_UPLOAD]

      config.services.niks3-auto-upload = {
        enable = true;
        authTokenFile = config.services.onepassword-secrets.secretPaths.niks3Token;
        serverUrl = network.services.niks3.url;
      };

      # --- [NIX]

      config.nix = {
        package = nixFor pkgs;
        channel.enable = false;
        extraOptions = "!include ${config.local.nix.tokenFile}";
        registry = lib.optionalAttrs host.homeManager {
          platform.to = {
            type = "git";
            url = "file://${host.flakeRoot}";
          };
        };
        buildMachines =
          hosts
          |> lib.filterAttrs (
            _: peer:
            peer.builder != null
            && (peer.system != host.system || peer.builder.speedFactor > (host.builder.speedFactor or 0))
          )
          |> lib.mapAttrsToList (
            name: peer:
            let
              inherit (self."${peer.class}Configurations".${name}.config) nix;
            in
            {
              hostName = peer.fqdn;
              sshKey = host.keys.identityFile;
              systems = [ peer.system ];
              inherit (peer.builder) speedFactor;
              maxJobs = peer.jobs;
              supportedFeatures = nix.settings.system-features;
            }
            // {
              darwin = {
                sshUser = deployUser peer;
                protocol = "ssh-ng";
              };
              nixos = {
                sshUser = "nix-ssh";
                inherit (nix.sshServe) protocol;
              };
            }
            .${peer.class}
          );
        distributedBuilds = config.nix.buildMachines != [ ];
        settings = sharedNixSettings // {
          keep-build-log = host.homeManager;
          post-build-hook = lib.mkForce (lib.getExe publishOutputs);
          nix-path = config.nix.nixPath;
          use-xdg-base-directories = true;
          min-free = "10G";
          max-free = "30G";
          max-jobs = host.jobs;
          cores = lib.mkIf (host.cores != null) host.cores;
          system-features = lib.mkIf (host.builder != null) (lib.mkForce host.builder.features);
          warn-large-path-threshold = largePath;
          lint-url-literals = "warn";
          lint-short-path-literals = "warn";
          substituters = lib.catAttrs "readUrl" hostCaches;
          trusted-public-keys = lib.catAttrs "publicKey" hostCaches;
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
    { config, lib, ... }:
    {

      # --- [OPTIONS]

      imports = [ inputs.niks3.darwinModules.niks3-auto-upload ];
      options.local.nix.storeUuid = lib.mkOption {
        type = lib.types.strMatching "[[:xdigit:]]{8}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{4}-[[:xdigit:]]{12}";
      };

      # --- [DAEMON]

      config.nix.settings = darwinSettings // {
        trusted-users = [ "@admin" ];
      };

      # --- [STORE_VOLUME]

      config.launchd.daemons.darwin-store = {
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
        ...
      }:
      let
        inherit (config.local) host;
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
              [
                "nixos-test"
                "uid-range"
              ]
              ++ lib.optional (lib.any (lib.hasPrefix "kvm-") config.boot.kernelModules) "kvm"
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
          OOMScoreAdjust = 250;
        };
        systemd.tmpfiles.settings.nix-builds."/nix/var/nix/builds/*"."R!" = { };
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
        serviceOnly = lib.mkIf (!lib.elem "agent-host" config.local.host.roles);
      in
      {
        environment.systemPackages = [ pkgs.dix ];
        nix = {
          daemonCPUSchedPolicy = serviceOnly "batch";
          daemonIOSchedClass = serviceOnly "idle";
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
