{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;

      # --- [PATHS] ----------------------------------------------------------------------

      mountBin = "/usr/local/libexec/nix-store-mount";

      # --- [NIX_STORE_MOUNT] ------------------------------------------------------------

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

      # --- [DAEMON] ---------------------------------------------------------------------

      config.nix = {
        daemonProcessType = "Interactive";
        settings = {
          trusted-users = [ "@admin" ];
          sandbox = "relaxed";
        };
      };

      # --- [STORE_VOLUME] ---------------------------------------------------------------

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
}
