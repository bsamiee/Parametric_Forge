{ config, inputs, ... }:
let
  inherit (config.local) network;
in
{
  flake.modules.generic.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let

      # --- [PATHS] ----------------------------------------------------------------------

      opState = "${config.local.env.xdg.stateHome}/op";
      secretFiles = {
        dir = opState;
        netrc = "${opState}/nix-netrc";
        tokens = "${opState}/nix-tokens.conf";
      };

      # --- [NIX_CACHE_PRUNE] ------------------------------------------------------------

      # Globs over the versioned directory names, so a Nix cache-format bump ages out the old copy too
      cachePrune = pkgs.writeShellApplication {
        name = "nix-cache-prune";
        runtimeInputs = [
          pkgs.findutils
          pkgs.git
        ];
        text = ''
          (($#)) || {
            printf 'usage: nix-cache-prune CACHE_ROOT...\n' >&2
            exit 2
          }
          shopt -s nullglob
          status=0
          for root; do
            # An eval cache leaves with its WAL and only once both are stale, since a fresh WAL marks a live writer
            evalCaches=("$root"/eval-cache-v*)
            ((''${#evalCaches[@]})) && while IFS= read -r -d "" db; do
              [[ -e $db-wal && -z ''${ find "$db-wal" -mtime +14 -print -quit; } ]] && continue
              rm -f -- "$db" "$db-wal" "$db-shm" || status=$?
            done < <(find "''${evalCaches[@]}" -maxdepth 1 -type f -name '*.sqlite' -mtime +14 -print0)
            for repo in "$root"/tarball-cache-v*; do
              packs=("$repo"/objects/pack/*.pack)
              ((''${#packs[@]})) || continue
              git -C "$repo" maintenance run --task=incremental-repack --quiet || status=$?
            done
          done
          exit "$status"
        '';
      };
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.nix = {
        cachePrunePackage = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = cachePrune;
        };
        maintenanceTime = lib.mkOption {
          readOnly = true;
          type = lib.types.attrsOf lib.types.ints.u8;
          default = {
            hour = 3;
            minute = 15;
          };
        };
        angrrPolicy = lib.mkOption {
          readOnly = true;
          inherit (pkgs.formats.toml { }) type;
          default.temporary-root-policies = {
            result = {
              path-regex = "/result[^/]*$";
              period = "3d";
            };
            nix-devshell = {
              path-regex = "/${lib.escapeRegex (baseNameOf config.local.env.devshellCache)}/";
              period = "14d";
            };
          };
        };
        # secrets-refresh writes where nix.conf reads, since !include skips a missing file without error
        secretFiles = lib.mkOption {
          readOnly = true;
          type = lib.types.attrsOf lib.types.str;
          default = secretFiles;
        };
      };

      # --- [NIX] ------------------------------------------------------------------------

      config.nix = {
        package = pkgs.nixVersions.latest;
        channel.enable = false;
        registry = removeAttrs inputs [ "self" ] |> lib.mapAttrs (_: flake: { inherit flake; });
        extraOptions = "!include ${secretFiles.tokens}";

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

          min-free = "10G";
          max-free = "30G";
          http3 = true;
          http-connections = 50;
          download-buffer-size = 268435456;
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

      # --- [NH] -------------------------------------------------------------------------

      config.programs.nh = {
        enable = true;
        flake = config.local.host.flakeRoot;
        clean.extraArgs = "--keep 3 --keep-since 3d --no-gcroots";
      };
      config.local.env.systemEnv = {
        NH_ELEVATION_STRATEGY = "passwordless";
        NH_NO_CHECKS = "1";
      };
    };
}
