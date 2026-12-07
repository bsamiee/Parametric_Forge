{
  config,
  host,
  inputs,
  lib,
  pkgs,
  ...
}:
let
  inherit (host) nixStoreUuid;
  nixStoreMount = pkgs.writeText "nix-store-mount" ''
    #!/bin/sh
    set -eu
    uuid='${nixStoreUuid}'
    log() {
      printf '%s [nix-store-mount] %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*"
    }

    if [ ! -d /nix ]; then
      if ! /usr/bin/grep -qE '^nix([[:space:]]|$)' /etc/synthetic.conf 2>/dev/null; then
        log "restoring nix entry in /etc/synthetic.conf"
        printf 'nix\n' >>/etc/synthetic.conf
        /bin/chmod 0644 /etc/synthetic.conf
        /usr/sbin/chown root:wheel /etc/synthetic.conf
      fi
      /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util -t || true
    fi

    fstab_line="UUID=''${uuid} /nix apfs rw,noatime,noauto,nobrowse,nosuid,nodev,owners # Nix Store"
    if ! /usr/bin/grep -qxF "$fstab_line" /etc/fstab 2>/dev/null; then
      log "updating /etc/fstab"
      tmp_fstab="/etc/fstab.nix-store-mount.$$"
      if [ -f /etc/fstab ]; then
        /usr/bin/grep -viE "^UUID=''${uuid}[[:space:]]" /etc/fstab >"$tmp_fstab" || true
      else
        : >"$tmp_fstab"
      fi
      printf '%s\n' "$fstab_line" >>"$tmp_fstab"
      /bin/chmod 0644 "$tmp_fstab"
      /usr/sbin/chown root:wheel "$tmp_fstab"
      /bin/mv -f "$tmp_fstab" /etc/fstab
    fi

    i=0
    while [ ! -d /nix/store ] && [ "$i" -lt 30 ]; do
      if [ -d '/Volumes/Nix Store' ] && /sbin/mount | /usr/bin/grep -q ' on /Volumes/Nix Store '; then
        log "unmounting mis-mounted /Volumes/Nix Store"
        /usr/sbin/diskutil unmount force '/Volumes/Nix Store' || true
      fi
      if /usr/sbin/diskutil info "$uuid" 2>/dev/null | /usr/bin/grep -q 'Locked:.*Yes'; then
        pw=$(/usr/bin/security find-generic-password -s 'Nix Store' -a 'Nix Store' -w /Library/Keychains/System.keychain 2>/dev/null || true)
        if [ -n "$pw" ]; then
          log "unlocking APFS volume $uuid"
          printf '%s\n' "$pw" | /usr/sbin/diskutil apfs unlockVolume "$uuid" -nomount -stdinpassphrase || true
        else
          log "keychain passphrase unavailable for $uuid"
        fi
      fi
      /usr/sbin/diskutil mount nobrowse -mountOptions rw,noatime,nosuid,nodev,owners -mountPoint /nix "$uuid" || true
      if [ -d /nix/store ]; then
        log "mounted /nix/store"
        exit 0
      fi
      i=$((i + 1))
      /bin/sleep 1
    done
    [ -d /nix/store ]
  '';
  angrrConfigRaw = (pkgs.formats.toml { }).generate "angrr-raw.toml" {
    temporary-root-policies = {
      result = {
        path-regex = "/result[^/]*$";
        period = "3d";
      };
      direnv = {
        path-regex = "/\\.direnv/";
        period = "14d";
      };
    };
  };
  angrrConfig = pkgs.runCommand "angrr-config.toml" { } ''
    ${lib.getExe pkgs.angrr} validate --no-global-config --config ${lib.escapeShellArg angrrConfigRaw} > "$out"
  '';
  nixMaintenance = pkgs.writeShellApplication {
    name = "nix-maintenance";
    runtimeInputs = [
      config.programs.nh.package
      config.nix.package
      pkgs.angrr
      pkgs.coreutils
    ];
    text = ''
      shopt -s nullglob
      status=0
      TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] start\n' -1
      printf -v dow '%(%u)T' -1
      angrr run --no-global-config --config ${lib.escapeShellArg angrrConfig} --no-prompt || {
        status=$?
        printf 'nix-maintenance: angrr exited with %d; continuing\n' "$status" >&2
      }
      args=(--keep 3 --keep-since 3d)
      if (( dow == 7 )); then
        args+=(--optimise)
      fi
      nh clean all "''${args[@]}" || status=$?
      if [[ -d /var/root/.cache/nix/eval-cache-v6 ]]; then
        /usr/bin/find /var/root/.cache/nix/eval-cache-v6 -type f -mtime +14 -delete || status=$?
      fi
      if (( dow == 7 )); then
        if [[ -d /nix/var/nix/temproots ]]; then
          /usr/bin/find /nix/var/nix/temproots -type f -mtime +10 -delete || status=$?
        fi
        # angrr skips dangling auto-gcroot symlinks whose target no longer exists
        if [[ -d /nix/var/nix/gcroots/auto ]]; then
          stale=()
          for link in /nix/var/nix/gcroots/auto/*; do
            if [[ -L $link && ! -e $link ]]; then
              stale+=("$link")
            fi
          done
          if (( ''${#stale[@]} )); then
            rm -f -- "''${stale[@]}" || status=$?
          fi
        fi
      fi
      TZ=UTC printf '%(%Y-%m-%dT%H:%M:%SZ)T [nix-maintenance] done (status=%d)\n' -1 "$status"
      exit "$status"
    '';
  };
  usersSpecHash =
    {
      inherit (config.users) knownUsers;
      users =
        config.users.users
        |> lib.filterAttrs (_: u: lib.elem u.name config.users.knownUsers)
        |> lib.mapAttrs (
          _: u: {
            inherit (u)
              name
              uid
              gid
              description
              home
              shell
              isHidden
              createHome
              ;
          }
        );
    }
    |> builtins.toJSON
    |> builtins.hashString "sha256";
in
{
  nix = {
    package = pkgs.nixVersions.latest;
    daemonProcessType = "Interactive";
    channel.enable = false;
    extraOptions = "!include ${host.user.home}/.local/state/op/nix-tokens.conf";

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
      flake-registry = "";

      # --- [USER_DIRECTORIES]
      use-xdg-base-directories = true;

      # --- [PERFORMANCE]
      max-jobs = 4;
      cores = 12;
      http3 = true;
      http-connections = 50;
      max-substitution-jobs = 32;
      min-free = "10G";
      max-free = "30G";
      max-silent-time = 1800;
      connect-timeout = 10;
      stalled-download-timeout = 30;
      narinfo-cache-negative-ttl = 60;
      fallback = true;

      # --- [BUILD_BEHAVIOR]
      keep-going = true;
      sandbox = "relaxed";
      warn-dirty = false;
      accept-flake-config = true;
      show-trace = true;
      log-lines = 100;
      trace-import-from-derivation = true;
      warn-large-path-threshold = "64M";
      lint-url-literals = "warn";
      lint-short-path-literals = "warn";

      # --- [CACHE_CONFIGURATION]
      substituters = [ "https://nix-cache.parametric-arsenal.cloud?priority=50" ];
      trusted-public-keys = [
        "nix-cache.parametric-arsenal.cloud-1:OWOPlkNBYbIC758cynh/l3U8wR2ZlTZaNj9dqZFpkqo="
      ];
      netrc-file = "${host.user.home}/.local/state/op/nix-netrc";
    };
  };

  # --- [ANGRR]
  environment.etc."angrr/config.toml".source = angrrConfig;

  # --- [NH]
  programs.nh = {
    enable = true;
    flake = host.flakeRoot;
  };

  # --- [ACTIVATION_CHECKS_AND_HARDENING]
  system = {
    checks.text = lib.mkMerge [
      (lib.mkOrder 1400 ''
        _checks_stamp=/var/db/nix-darwin-checks-users.stamp
        _checks_sig="${usersSpecHash}:''${ /usr/bin/stat -f '%m:%i' /var/db/dslocal/nodes/Default/users 2>/dev/null || true; }"
        _checks_prev=""
        if [[ -f $_checks_stamp ]]; then
          IFS= read -r _checks_prev <"$_checks_stamp" || true
        fi
        _checks_apps=('/Applications/Nix Apps'/*.app)
        if [[ ''${checkActivation:-0} -eq 1 || $_checks_prev != "$_checks_sig" || -e ''${_checks_apps[0]:-} || -L ''${_checks_apps[0]:-} ]]; then
      '')
      (lib.mkOrder 1600 ''
          _checks_apps=('/Applications/Nix Apps'/*.app)
          if [[ ''${checkActivation:-0} -ne 1 && ! -e ''${_checks_apps[0]:-} && ! -L ''${_checks_apps[0]:-} ]]; then
            printf '%s\n' "$_checks_sig" >"$_checks_stamp"
          fi
        fi
      '')
    ];

    activationScripts = {
      # --- [ROOT_VOLUME_MOUNT_HELPER]
      preActivation.text = ''
        /usr/bin/cmp -s ${nixStoreMount} /usr/local/libexec/nix-store-mount 2>/dev/null \
          || { /usr/bin/install -d -m 0755 -o root -g wheel /usr/local/libexec && /usr/bin/install -m 0755 -o root -g wheel ${nixStoreMount} /usr/local/libexec/nix-store-mount; }
      '';

      # --- [USERS_STAMP_GATE]
      users.text = lib.mkMerge [
        (lib.mkBefore ''
          _users_stamp=/var/db/nix-darwin-users.stamp
          _users_sig="${usersSpecHash}:''${ /usr/bin/stat -f '%m:%i' /var/db/dslocal/nodes/Default/users 2>/dev/null || true; }"
          _users_prev=""
          if [[ -f $_users_stamp ]]; then
            IFS= read -r _users_prev <"$_users_stamp" || true
          fi
          if [[ $_users_prev != "$_users_sig" ]]; then
        '')
        (lib.mkOrder 2000 ''
            printf '%s\n' "${usersSpecHash}:''${ /usr/bin/stat -f '%m:%i' /var/db/dslocal/nodes/Default/users 2>/dev/null || true; }" >"$_users_stamp"
          fi
        '')
      ];

      # --- [APPLICATIONS_STAMP_GATE]
      applications.text = lib.mkMerge [
        (lib.mkBefore ''
          _apps_stamp=/var/db/nix-darwin-applications.stamp
          _apps_dir='/Applications/Nix Apps'
          _apps_sig=""
          _apps_entries=("$_apps_dir"/*)
          if [[ -d $_apps_dir && ! -L $_apps_dir && ! -e ''${_apps_entries[0]:-} && ! -L ''${_apps_entries[0]:-} ]]; then
            _apps_sig="${config.system.build.applications}:''${ /usr/bin/stat -f '%m:%i' "$_apps_dir" 2>/dev/null || true; }"
          fi
          _apps_prev=""
          if [[ -f $_apps_stamp ]]; then
            IFS= read -r _apps_prev <"$_apps_stamp" || true
          fi
          if [[ -z $_apps_sig || $_apps_prev != "$_apps_sig" ]]; then
        '')
        (lib.mkOrder 2000 ''
            _apps_entries=("$_apps_dir"/*)
            if [[ -d $_apps_dir && ! -L $_apps_dir && ! -e ''${_apps_entries[0]:-} && ! -L ''${_apps_entries[0]:-} ]]; then
              printf '%s\n' "${config.system.build.applications}:''${ /usr/bin/stat -f '%m:%i' "$_apps_dir" 2>/dev/null || true; }" >"$_apps_stamp"
            else
              rm -f "$_apps_stamp"
            fi
          fi
        '')
      ];

      # --- [NIX_DAEMON_RELOAD]
      nix-daemon.text = lib.mkForce ''
        if [[ -e /etc/nix/nix.custom.conf ]]; then
          mv /etc/nix/nix.custom.conf{,.before-nix-darwin}
        fi
        reload=0
        if { [[ ! /etc/nix/nix.conf -ef /run/current-system/etc/nix/nix.conf ]] \
            && ! /usr/bin/cmp -s /etc/nix/nix.conf /run/current-system/etc/nix/nix.conf; } \
          || { [[ -e /etc/nix/machines || -e /run/current-system/etc/nix/machines ]] \
            && [[ ! /etc/nix/machines -ef /run/current-system/etc/nix/machines ]] \
            && ! /usr/bin/cmp -s /etc/nix/machines /run/current-system/etc/nix/machines; } \
          || ! /usr/bin/cmp -s /Library/LaunchDaemons/org.nixos.nix-daemon.plist /run/current-system/Library/LaunchDaemons/org.nixos.nix-daemon.plist; then
          reload=1
          echo "reloading nix-daemon..." >&2
          /bin/launchctl kill HUP system/org.nixos.nix-daemon || true
        fi
        if (( reload )) || [[ ! -S /nix/var/nix/daemon-socket/socket ]]; then
          while ! nix-store --store daemon -q --hash ${pkgs.stdenv.shell} &>/dev/null; do
            echo "waiting for nix-daemon" >&2
            /bin/launchctl kickstart system/org.nixos.nix-daemon
          done
        fi
      '';
    };
  };

  # --- [DAEMONS]
  launchd.daemons = {
    darwin-store.serviceConfig = {
      Label = "org.nixos.darwin-store";
      RunAtLoad = true;
      KeepAlive.SuccessfulExit = false;
      ThrottleInterval = 10;
      ProgramArguments = [ "/usr/local/libexec/nix-store-mount" ];
      StandardOutPath = "/var/log/nix-store-mount.log";
      StandardErrorPath = "/var/log/nix-store-mount.log";
    };

    nix-maintenance.serviceConfig = {
      Label = "dev.bsamiee.nix-maintenance";
      ProgramArguments = [ (lib.getExe nixMaintenance) ];
      WorkingDirectory = "/var/root";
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
