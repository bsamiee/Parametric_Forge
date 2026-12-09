{ config, inputs, ... }:
let
  inherit (config.local) network hosts;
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

      # secrets-refresh writes where nix.conf reads, since !include skips a missing file without error
      options.local.nix.secretFiles = lib.mkOption {
        readOnly = true;
        type = lib.types.submodule {
          options = lib.genAttrs [ "dir" "netrc" "tokens" ] (_: lib.mkOption { type = lib.types.str; });
        };
        default = secretFiles;
      };

      # --- [NIX] ------------------------------------------------------------------------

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

      # --- [NH] -------------------------------------------------------------------------

      config.programs.nh = {
        enable = true;
        flake = config.local.host.flakeRoot;
      };
      config.local.env.systemEnv = {
        NH_ELEVATION_STRATEGY = "passwordless";
        NH_NO_CHECKS = "1";
      };
    };
}
