{ config, inputs, ... }:
let
  inherit (config.local) services;

  angrrPolicy = {
    temporary-root-policies = {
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
in
{
  # Exposed once for both Darwin (/etc/angrr/config.toml) and NixOS (services.angrr.settings).
  local.lib.angrrPolicy = angrrPolicy;

  flake.modules.generic.core =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
    in
    {
      nix = {
        package = pkgs.nixVersions.latest;
        channel.enable = false;

        # --- [REGISTRY]
        registry = removeAttrs inputs [ "self" ] |> lib.mapAttrs (_: flake: { inherit flake; });

        settings = {
          experimental-features = [
            "nix-command"
            "flakes"
            "pipe-operators"
          ];
          nix-path = [ "nixpkgs=flake:nixpkgs" ];
          flake-registry = "";

          # --- [USER_DIRECTORIES]
          use-xdg-base-directories = true;

          # --- [PERFORMANCE_AND_SUBSTITUTION]
          # download-buffer-size (1 MiB) and nar-buffer-size (32 MiB) stay at Nix 2.36 defaults.
          max-jobs = host.build.maxJobs;
          min-free = host.build.minFree;
          max-free = host.build.maxFree;
          http3 = true;
          http-connections = 50;
          max-substitution-jobs = 32;
          max-silent-time = 1800;
          connect-timeout = 10;
          stalled-download-timeout = 30;
          narinfo-cache-negative-ttl = 60;
          narinfo-cache-positive-ttl = 604800;
          fallback = true;
          builders-use-substitutes = lib.mkDefault true;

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

          # --- [CACHE_CONFIGURATION]
          substituters = [
            services.llmCache.url
            services.nixCache.url
          ];
          trusted-public-keys = [
            services.llmCache.publicKey
            services.nixCache.publicKey
          ];
        }
        // lib.optionalAttrs (host.build.cores != 0) {
          inherit (host.build) cores;
        };
      };

      # --- [NH]
      programs.nh = {
        enable = true;
        flake = host.flakeRoot;
      };
    };
}
