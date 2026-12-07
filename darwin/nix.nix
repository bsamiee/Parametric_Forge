{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  nixStoreMount = pkgs.writeText "nix-store-mount" ''
    #!/bin/sh
    i=0
    while [ ! -d /nix/store ] && [ "$i" -lt 30 ]; do
      /usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain \
        | /usr/sbin/diskutil apfs unlockVolume 'DF3F5213-C3A9-46FB-8795-8F6AD98351A3' -nomount -stdinpassphrase || true
      /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,owners -mountPoint /nix 'DF3F5213-C3A9-46FB-8795-8F6AD98351A3' || true
      [ -d /nix/store ] && exit 0
      i=$((i + 1))
      /bin/sleep 1
    done
    [ -d /nix/store ]
  '';
  nixMaintenance = pkgs.writeShellApplication {
    name = "nix-maintenance";
    runtimeInputs = [
      pkgs.nh
      config.nix.package
    ];
    text = ''
      nh clean all --keep 3 --keep-since 3d
      printf -v dow '%(%u)T' -1
      (( dow == 7 )) && nix store optimise || true
    '';
  };
in
{
  nix = {
    package = pkgs.nixVersions.nix_2_36;
    channel.enable = false;

    # --- [REGISTRY]
    registry = removeAttrs inputs [ "self" ] |> lib.mapAttrs (_: flake: { inherit flake; });

    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
        "pipe-operators"
      ];
      trusted-users = [ "@admin" ];
      nix-path = [ "nixpkgs=flake:nixpkgs" ];

      # --- [USER_DIRECTORIES]
      use-xdg-base-directories = true;

      # --- [PERFORMANCE]
      max-jobs = 2;
      cores = 12;
      http3 = true;
      http-connections = 50;
      max-substitution-jobs = 32;
      download-buffer-size = 268435456;
      connect-timeout = 10;
      stalled-download-timeout = 30;
      narinfo-cache-negative-ttl = 60;
      fallback = true;

      # --- [BUILD_BEHAVIOR]
      keep-going = true;
      keep-outputs = true;
      sandbox = "relaxed";
      warn-dirty = false;
      accept-flake-config = true;
      show-trace = true;
      log-lines = 100;
      lint-url-literals = "warn";
      lint-short-path-literals = "warn";

      # --- [CACHE_CONFIGURATION]
      substituters = lib.mkForce [
        "https://cache.nixos.org"
        "https://nix-cache.parametric-arsenal.cloud"
        "https://nix-community.cachix.org"
      ];
      trusted-public-keys = lib.mkForce [
        "cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY="
        "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo="
        "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      ];
      netrc-file = "${host.user.home}/.local/state/op/nix-netrc";
    };
  };

  # --- [NH]
  programs.nh = {
    enable = true;
    flake = host.flakeRoot;
  };

  # --- [ROOT_VOLUME_MOUNT_HELPER]
  system.activationScripts.preActivation.text = ''
    /usr/bin/cmp -s ${nixStoreMount} /usr/local/libexec/nix-store-mount 2>/dev/null \
      || { /usr/bin/install -d -m 0755 -o root -g wheel /usr/local/libexec && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} /usr/local/libexec/nix-store-mount; }
  '';

  # --- [DAEMONS]
  launchd.daemons = {
    darwin-store.serviceConfig = {
      Label = "org.nixos.darwin-store";
      RunAtLoad = true;
      ProgramArguments = [ "/usr/local/libexec/nix-store-mount" ];
      StandardOutPath = "/var/log/nix-store-mount.log";
      StandardErrorPath = "/var/log/nix-store-mount.log";
    };

    nix-maintenance.serviceConfig = {
      Label = "dev.bsamiee.nix-maintenance";
      ProgramArguments = [ (lib.getExe nixMaintenance) ];
      StartCalendarInterval = [
        {
          Hour = 3;
          Minute = 15;
        }
      ];
      LowPriorityIO = true;
      LowPriorityBackgroundIO = true;
      ProcessType = "Background";
      StandardOutPath = "/var/log/nix-maintenance.log";
      StandardErrorPath = "/var/log/nix-maintenance.log";
    };
  };
}
