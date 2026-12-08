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
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.nix.angrrPolicy = lib.mkOption {
        readOnly = true;
        inherit (pkgs.formats.toml { }) type;
        default.temporary-root-policies = {
          result = {
            path-regex = "/result[^/]*$";
            period = "3d";
          };
          nix-devshell = {
            path-regex = "/nix-devshell/";
            period = "14d";
          };
        };
      };

      # --- [NIX] ------------------------------------------------------------------------

      config.nix =
        let
          opState = "${config.local.env.xdg.stateHome}/op";
        in
        {
          package = pkgs.nixVersions.latest;
          channel.enable = false;
          registry = removeAttrs inputs [ "self" ] |> lib.mapAttrs (_: flake: { inherit flake; });
          extraOptions = "!include ${opState}/nix-tokens.conf";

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
            netrc-file = "${opState}/nix-netrc";
          };
        };

      # --- [NH] -------------------------------------------------------------------------

      config.programs.nh = {
        enable = true;
        flake = config.local.host.flakeRoot;
        clean.extraArgs = "--keep 3 --keep-since 3d --no-gcroots";
      };
    };
}
