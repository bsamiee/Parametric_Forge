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
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.nix = {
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
          ];
          nix-path = config.nix.nixPath;
          flake-registry = "";
          use-xdg-base-directories = true;

          # --- [PERFORMANCE_AND_SUBSTITUTION]

          min-free = "10G";
          max-free = "30G";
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
