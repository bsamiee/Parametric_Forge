{ config, inputs, ... }:
let
  inherit (config.local) network hosts;
in
{
  flake.modules = {

    # --- [GENERIC] ----------------------------------------------------------------------

    generic.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let

        # --- [PATHS]

        opState = "${config.local.env.xdg.stateHome}/op";
        secretFiles = {
          dir = opState;
          netrc = "${opState}/nix-netrc";
          tokens = "${opState}/nix-tokens.conf";
        };
      in
      {

        # --- [OPTIONS]

        # secrets-refresh writes where nix.conf reads, since !include skips a missing file without error
        options.local.nix.secretFiles = lib.mkOption {
          readOnly = true;
          type = lib.types.submodule {
            options = lib.genAttrs [ "dir" "netrc" "tokens" ] (_: lib.mkOption { type = lib.types.str; });
          };
          default = secretFiles;
        };

        # --- [NIX]

        config.nix = {
          package = pkgs.nixVersions.latest;
          channel.enable = false;
          registry = removeAttrs inputs [ "self" ] |> lib.mapAttrs (_: flake: { inherit flake; });
          extraOptions = "!include ${secretFiles.tokens}";
          # Tailnet peers with a builder row take foreign-system builds, the root daemon authenticating through Tailscale SSH
          buildMachines = lib.optionals (!config.local.host.isVm) (
            removeAttrs hosts [ config.local.host.name ]
            |> lib.filterAttrs (_: peer: peer.builder != null)
            |> lib.mapAttrsToList (
              _: peer: {
                hostName = peer.fqdn;
                inherit (peer) sshUser;
                systems = [ peer.system ];
                protocol = "ssh-ng";
                inherit (peer.builder) maxJobs;
                supportedFeatures = peer.builder.features;
              }
            )
          );
          distributedBuilds = config.nix.buildMachines != [ ];

          settings = {

            # --- [FEATURES_AND_PATHS]

            experimental-features = [
              "nix-command"
              "flakes"
              "pipe-operators"
              "parse-toml-timestamps"
              "blake3-hashes"
              "fetch-closure"
            ];
            nix-path = config.nix.nixPath;
            flake-registry = "";
            use-xdg-base-directories = true;

            # --- [PERFORMANCE_AND_SUBSTITUTION]

            # ssh-ng hands each remote builder the client's cores, so one width holds on every builder
            cores = lib.mkDefault 4;
            min-free = lib.mkDefault "10G";
            max-free = lib.mkDefault "30G";
            auto-optimise-store = true;
            http3 = true;
            http-connections = 50;
            max-substitution-jobs = 32;
            max-silent-time = 1800;
            connect-timeout = 10;
            stalled-download-timeout = 30;
            narinfo-cache-negative-ttl = 60;
            narinfo-cache-positive-ttl = 604800;
            fallback = true;
            builders-use-substitutes = true;

            # --- [BUILD_BEHAVIOR]

            keep-going = true;
            warn-dirty = false;
            accept-flake-config = true;
            show-trace = true;
            log-lines = 100;
            trace-import-from-derivation = true;
            warn-large-path-threshold = "64M";
            lint-url-literals = "warn";
            lint-short-path-literals = "warn";

            # --- [CACHES]

            substituters = lib.mapAttrsToList (_: cache: cache.url) network.caches;
            trusted-public-keys = lib.mapAttrsToList (_: cache: cache.publicKey) network.caches;
            netrc-file = secretFiles.netrc;
          };
        };

        # --- [NH]

        config.programs.nh = {
          enable = true;
          flake = config.local.host.flakeRoot;
        };
        config.local.env.systemEnv = {
          NH_ELEVATION_STRATEGY = "passwordless";
          NH_NO_CHECKS = "1";
        };
      };

    # --- [DARWIN] -----------------------------------------------------------------------

    darwin.base =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        inherit (config.local) host;

        # --- [PATHS]

        mountBin = "/usr/local/libexec/nix-store-mount";

        # --- [NIX_STORE_MOUNT]

        hasNixStore = host.nixStoreUuid != null;
        nixStoreMount = pkgs.writeText "nix-store-mount" ''
          #!/bin/sh
          set -eu
          [ ! -d /nix/store ] || exit 0
          uuid=${lib.escapeShellArg host.nixStoreUuid}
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

        # --- [DAEMON]

        config.nix = {
          daemonProcessType = "Interactive";
          settings = {
            trusted-users = [ "@admin" ];
            sandbox = "relaxed";
          };
        };

        # --- [STORE_VOLUME]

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

    # --- [NIXOS] ------------------------------------------------------------------------

    nixos.base =
      { config, lib, ... }:
      let
        inherit (config.local.host) builder;
      in
      {

        # --- [DAEMON]

        nix.settings = {
          experimental-features = [
            "auto-allocate-uids"
            "cgroups"
          ];
          trusted-users = [ "@wheel" ];
          auto-allocate-uids = true;
          use-cgroups = true;
          # NixOS adds kvm and nixos-test without probing /dev/kvm, so a builder row states the host's real features,
          # and uid-range returns since the explicit list drops the one Nix adds for auto-allocate-uids
          system-features =
            if builder != null then lib.mkForce (builder.features ++ [ "uid-range" ]) else [ "uid-range" ];
          max-jobs = lib.mkIf (builder != null) builder.maxJobs;
        };
        nix.buildLogRetention = "30d";
        # Upstream nix-daemon.service sets an empty Delegate=, and use-cgroups needs it true
        systemd.services.nix-daemon.serviceConfig.Delegate = true;
      };

    # --- [HOME_MANAGER_BASE] ------------------------------------------------------------

    homeManager.base =
      {
        config,
        lib,
        options,
        pkgs,
        zshInit,
        zshOrder,
        ...
      }:
      let

        # --- [COMMA_PICKER]

        commaPicker = pkgs.writeShellApplication {
          name = "comma-picker";
          text = ''
            if [[ -t 2 && ''${TERM:-dumb} != dumb && ! -v CI && ! -v CLAUDECODE ]]; then
              exec ${lib.getExe config.programs.fzf.package} "$@"
            fi
            printf 'comma: multiple packages match (non-interactive):\n%s\n' "$(</dev/stdin)" >&2
            exit 1
          '';
        };

        # --- [ZSH_INIT_SCRIPT]

        nixYourShellInit = zshInit "nix-your-shell-init" { } ''
          ${lib.getExe config.programs.nix-your-shell.package} --absolute ${lib.escapeShellArg config.local.host.shell} > $out/init.zsh
        '';
      in
      {
        imports = [ inputs.nix-index-database.homeModules.nix-index ];

        # --- [COMMA]

        home.sessionVariables.COMMA_PICKER = lib.getExe commaPicker;
        programs.nix-index-database.comma.enable = true;

        # --- [NIX_INDEX]

        programs.nix-index.symlinkToCacheHome = false;

        # --- [NIX_YOUR_SHELL]

        programs.nix-your-shell.enable = true;

        # --- [NIX_SEARCH_TV]

        programs.nix-search-tv = {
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
            experimental.options_file.local-home = "${pkgs.writeText "local-home-options.json" (
              (pkgs.nixosOptionsDoc {
                options = { inherit (options) local; };
                transformOptions =
                  option:
                  let
                    # Home Manager evaluates under the prefix of its host or test node, which documented names drop
                    loc = lib.drop (lib.length options.home.username.loc - 2) option.loc;
                  in
                  option
                  // {
                    inherit loc;
                    name = lib.showOption loc;
                    # Store-path declaration links embed the flake source hash and break cross-commit/move drvPath invariance
                    declarations = [ ];
                  };
              }).optionsNix
              |> builtins.toJSON
              |> builtins.unsafeDiscardStringContext
            )}";
          };
        };

        # --- [ZSH_INIT]

        programs.zsh.initContent = lib.mkOrder zshOrder.nixYourShell ''
          source ${nixYourShellInit}/init.zsh
        '';
      };

    # --- [HOME_MANAGER_DEV] -------------------------------------------------------------

    homeManager.dev =
      { config, lib, ... }:
      {

        # --- [NIX_INIT]

        programs.nix-init = {
          enable = true;
          settings.access-tokens."github.com".command = [
            (lib.getExe config.programs.gh.package)
            "auth"
            "token"
          ];
        };
      };
  };
}
