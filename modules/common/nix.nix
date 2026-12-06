{
  host,
  inputs,
  lib,
  pkgs,
  ...
}: {
  nix = {
    enable = true;
    package = pkgs.nixVersions.nix_2_36;
    channel.enable = false;

    # --- [REGISTRY]
    registry = lib.mapAttrs (_: flake: {inherit flake;}) (removeAttrs inputs ["self"]);

    # --- [STORE_OPTIMISATION]
    optimise = {
      automatic = true;
      interval = [
        {
          Weekday = 0;
          Hour = 4;
          Minute = 15;
        }
      ];
    };

    settings = {
      experimental-features = ["nix-command" "flakes" "pipe-operators"];
      trusted-users = lib.mkForce ["root" "@admin"];
      nix-path = ["nixpkgs=flake:nixpkgs"];

      # --- [USER_DIRECTORIES]
      use-xdg-base-directories = true;

      # --- [PERFORMANCE]
      max-jobs = 2;
      cores = 12;
      http3 = true;
      http-connections = 50;
      max-substitution-jobs = 32;
      always-allow-substitutes = false;
      download-buffer-size = 268435456;
      connect-timeout = 10;

      # --- [BUILD_BEHAVIOR]
      keep-going = true;
      keep-outputs = true;
      keep-derivations = true;
      eval-cache = true;
      auto-optimise-store = false;
      sandbox = false;
      warn-dirty = false;
      accept-flake-config = true;
      show-trace = true;
      log-lines = 100;

      # --- [CACHE_CONFIGURATION]
      substituters = lib.mkForce [
        "https://cache.nixos.org"
        "https://nix-community.cachix.org"
      ];
      trusted-public-keys = lib.mkForce [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
    };
  };

  # --- [NIX_DAEMON]
  services.nix-daemon.enableSocketListener = false;

  # --- [NH]
  programs.nh = {
    enable = true;
    flake = host.flakeRoot;
    clean = {
      enable = true;
      interval = [
        {
          Hour = 3;
          Minute = 15;
        }
      ];
      extraArgs = "--keep 3 --keep-since 3d";
    };
  };

  # --- [FILEVAULT_NIX_STORE]
  launchd.daemons.darwin-store.serviceConfig = {
    Label = "org.nixos.darwin-store";
    RunAtLoad = true;
    ProgramArguments = [
      "/bin/sh"
      "-c"
      ''[ -d /nix/store ] || /usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain | /usr/sbin/diskutil apfs unlockVolume 'DF3F5213-C3A9-46FB-8795-8F6AD98351A3' -mountpoint '/nix' -stdinpassphrase''
    ];
    StandardOutPath = "/var/log/nix-store-mount.log";
    StandardErrorPath = "/var/log/nix-store-mount.log";
  };

  # --- [EVAL_CACHE_PRUNE]
  launchd.user.agents.nix-eval-cache-prune.serviceConfig = {
    Label = "dev.bsamiee.nix-eval-cache-prune";
    ProgramArguments = [
      "/bin/sh"
      "-c"
      ''[ -d "$1" ] && /usr/bin/find "$1" -name '*.sqlite*' -mtime +14 -delete || true''
      "nix-eval-cache-prune"
      "${host.user.home}/.cache/nix/eval-cache-v6"
    ];
    StartCalendarInterval = [
      {
        Weekday = 0;
        Hour = 4;
        Minute = 0;
      }
    ];
    ProcessType = "Background";
  };
}
