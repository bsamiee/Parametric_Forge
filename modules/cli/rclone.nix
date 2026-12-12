{ lib, siteOptions, ... }:
let

  # --- [REMOTE_ENV] ---------------------------------------------------------------------

  remoteEnvOf =
    remotes:
    lib.concatMapAttrs (
      name: attrs:
      let
        prefix = "RCLONE_CONFIG_${lib.toUpper name}_";
      in
      lib.mapAttrs' (k: v: lib.nameValuePair "${prefix}${lib.toUpper k}" (toString v)) attrs
    ) remotes;
in
{

  # --- [WRAPPERS] -----------------------------------------------------------------------

  local.wrappers.rclone =
    {
      config,
      lib,
      pkgFor,
      ...
    }:
    {
      options = {
        cacheDir = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
        remotes = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.str);
          default = { };
        };
        secretEnvFile = lib.mkOption {
          type = lib.types.nullOr lib.types.str;
          default = null;
        };
      };

      config = {
        package = lib.mkDefault (pkgFor "rclone");
        # Flake-level pkgs.wrapped.rclone stays binary; HM switches to shell solely for --run
        wrapperImplementation = lib.mkIf (config.secretEnvFile != null) "shell";
        envDefault = {
          RCLONE_ASK_PASSWORD = "false";
          RCLONE_USE_JSON_LOG = "true";
          RCLONE_ONEDRIVE_DELTA = "true";
        }
        // lib.optionalAttrs (config.cacheDir != null) {
          RCLONE_CACHE_DIR = config.cacheDir;
        }
        // remoteEnvOf config.remotes;
        runShell =
          lib.optional (config.secretEnvFile != null)
            "[ ! -r ${lib.escapeShellArg config.secretEnvFile} ] || . ${lib.escapeShellArg config.secretEnvFile}";
        passthru.envKeys = lib.attrNames config.envDefault;
      };
    };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  flake.modules.homeManager.base =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      canMount = isDarwin || (osConfig.programs.fuse.enable or false);
      inherit (config.local) host secrets user;
      inherit (config.local.site) hosts network;

      # --- [PATHS]

      # HM programs.ssh.package defaults to null on Linux; always pin Nix OpenSSH
      sshBin = lib.getExe' (lib.defaultTo pkgs.openssh config.programs.ssh.package) "ssh";
      cacheDir = "${config.xdg.cacheHome}/rclone";
      nfsCacheDir = "${cacheDir}/nfs-handles";
      mountRoot = "${cacheDir}/mounts";

      # --- [REMOTES]

      peerRemotes =
        hosts
        |> lib.filterAttrs (
          name: peer: name != host.name && peer.class == "nixos" && lib.elem "server" peer.roles
        )
        |> lib.mapAttrs (
          name: _: {
            type = "sftp";
            # External ssh enforces /etc/ssh/ssh_known_hosts; omit restated/ignored known_hosts_file
            ssh = "${sshBin} root@${name}";
            shell_type = "unix";
            md5sum_command = "md5sum";
            sha1sum_command = "sha1sum";
          }
        );

      cloudRemotes = {
        b2.type = "b2";
        r2 = {
          type = "s3";
          provider = "Cloudflare";
          region = "auto";
          endpoint = "https://${network.cloudflare.r2Endpoint}";
        };
        drive_work = {
          type = "drive";
          impersonate = user.workEmail;
          service_account_file = secrets.gamServiceAccount;
        };
      }
      // lib.optionalAttrs (network.services ? storage) {
        storage = {
          type = "s3";
          provider = "Other";
          region = "us-east-1";
          # Omit restated force_path_style (provider = "Other" defaults to path-style)
          endpoint = network.services.storage.url;
        };
      }
      //
        lib.optionalAttrs
          ((network.tailnet.taildrive.enable or false) && (network.tailnet.taildrive.name or null) != null)
          {
            taildrive = {
              type = "webdav";
              url = "http://100.100.100.100:8080/${network.tailnet.taildrive.name}";
              vendor = "other";
            };
          };

      rclonePkg = pkgs.wrapped.rclone.wrap {
        inherit cacheDir;
        secretEnvFile = secrets.rcloneEnv;
        remotes = peerRemotes // cloudRemotes;
      };

      # --- [RCLONE_MOUNT]

      rcloneMount = pkgs.writeShellApplication {
        name = "rclone-mount";
        # NEVER add pkgs.fuse3 on Linux; it shadows NixOS setuid /run/wrappers/bin/fusermount3 with EPERM
        runtimeInputs = [
          pkgs.coreutils
          rclonePkg
        ];
        text = ''
          mount_root=${lib.escapeShellArg mountRoot}
          ${lib.optionalString isDarwin "nfs_cache_dir=${lib.escapeShellArg nfsCacheDir}"}
          usage() { printf 'usage: rclone-mount <up [--ro] [--daemon]${lib.optionalString isDarwin " [--fskit]"} <remote[:path]> [dir] | down <target> | list>\n' >&2; }
          sub=''${1:-}
          case $sub in
            -h | --help) usage; exit 0 ;;
            list | ls)
              while IFS= read -r line; do
                [[ $line == *"$mount_root"* || $line == *fuse.rclone* ]] && printf '%s\n' "$line"
              done < <(${if isDarwin then "/sbin/mount" else "mount"})
              ;;
            down | umount)
              target=''${2:?missing mount target}
              if [[ $target != /* ]]; then
                target=''${target%:}
                target="$mount_root/''${target//[^A-Za-z0-9._-]/-}"
              fi
              exec ${if isDarwin then "/sbin/umount" else "/run/wrappers/bin/fusermount3 -u"} -- "$target"
              ;;
            up | mount)
              shift
              ${lib.optionalString isDarwin "daemon=0; fskit=0"}
              extra=()
              while (($#)); do
                case $1 in
                  --ro | --read-only) extra+=(--read-only); shift ;;
                  --daemon) ${lib.optionalString isDarwin "daemon=1; "}extra+=(--daemon); shift ;;
                  ${lib.optionalString isDarwin "--fskit) fskit=1; shift ;;"}
                  --) shift; break ;;
                  -*) extra+=("$1"); shift ;;
                  *) break ;;
                esac
              done
              spec=''${1:?missing remote[:path]}
              [[ $spec == *:* ]] || spec="$spec:"
              safe=''${spec%:}
              safe=''${safe//[^A-Za-z0-9._-]/-}
              mp=''${2:-$mount_root/$safe}
              [[ -d $mp ]] || mkdir -p -- "$mp"
              ${
                if isDarwin then
                  ''
                    if (( fskit )); then
                      # Opt-in macOS 27 FSKit backend (caveat: setxattr ENOSYS breaks Finder copies of xattr files)
                      mount_args=(
                        mount
                        -o backend=fskit
                        --volname "$safe"
                        --vfs-cache-mode=full
                        --vfs-cache-max-size=4G
                        --vfs-cache-min-free-space=10G
                        --noapplexattr
                      )
                    else
                      [[ -d $nfs_cache_dir ]] || mkdir -p -- "$nfs_cache_dir"
                      # Omit --volname (invalid on nfsmount) and restated dir-cache/poll/max-age defaults
                      mount_args=(
                        nfsmount
                        --vfs-cache-mode=full
                        --vfs-cache-max-size=4G
                        --vfs-cache-min-free-space=10G
                        --nfs-cache-type=disk
                        --nfs-cache-dir="$nfs_cache_dir"
                        --noapplexattr
                      )
                    fi
                    if (( daemon )); then
                      exec ${lib.getExe rclonePkg} "''${mount_args[@]}" "''${extra[@]}" -- "$spec" "$mp"
                    fi
                    rclone_pid=""
                    cleanup() {
                      local rc=$?
                      trap - EXIT INT TERM
                      # Unmount NFS cleanly before terminating rclone to prevent Finder's interrupted-connection modal
                      /sbin/umount "$mp" 2>/dev/null || :
                      if [[ -n $rclone_pid ]] && kill -0 "$rclone_pid" 2>/dev/null; then
                        kill -TERM "$rclone_pid" 2>/dev/null || :
                        wait "$rclone_pid" 2>/dev/null || :
                      fi
                      exit "$rc"
                    }
                    trap cleanup EXIT INT TERM
                    ${lib.getExe rclonePkg} "''${mount_args[@]}" "''${extra[@]}" -- "$spec" "$mp" &
                    rclone_pid=$!
                    wait "$rclone_pid"
                  ''
                else
                  ''
                    mount_args=(
                      mount
                      --vfs-cache-mode=full
                      --vfs-cache-max-size=4G
                      --vfs-cache-min-free-space=10G
                    )
                    exec ${lib.getExe rclonePkg} "''${mount_args[@]}" "''${extra[@]}" -- "$spec" "$mp"
                  ''
              }
              ;;
            *) usage; exit 2 ;;
          esac
        '';
      };

      # --- [CLOUD_TOOLS]

      # Canonical cd -P guard preventing accidental FileProvider hydration via ~/OneDrive* / ~/* - Google Drive symlinks
      cloudGuard = lib.optionalString isDarwin ''
        if [[ ''${CLOUD_GUARD_ALLOW:-0} != 1 ]]; then
          _cg_home=${lib.escapeShellArg config.home.homeDirectory}
          _cg_resolve() {
            local p=$1 tail="" dir parent
            while [[ -n $p && ! -e $p && ! -L $p ]]; do
              tail="/''${p##*/}$tail"
              [[ $p == */* ]] || { p="."; break; }
              p=''${p%/*}
              [[ -n $p ]] || p="/"
            done
            if [[ -L $p && ! -d $p ]]; then
              p=$(${lib.getExe' pkgs.coreutils "realpath"} -m -- "$p" 2>/dev/null) || return 1
              REPLY="''${p%/}$tail"
            elif [[ -d $p ]]; then
              dir=$(cd -P -- "$p" 2>/dev/null && pwd -P) || return 1
              REPLY="''${dir%/}$tail"
            else
              if [[ $p == */* ]]; then
                parent=''${p%/*}
                dir=$(cd -P -- "''${parent:-/}" 2>/dev/null && pwd -P) || return 1
              else
                dir=$(pwd -P)
              fi
              REPLY="''${dir%/}/''${p##*/}$tail"
            fi
          }
          _cg_end_opts=0
          for _cg_arg in "$@"; do
            if (( ! _cg_end_opts )); then
              if [[ $_cg_arg == -- ]]; then
                _cg_end_opts=1
                continue
              elif [[ $_cg_arg == -* ]]; then
                continue
              fi
            fi
            [[ $_cg_arg == *:* && $_cg_arg != /* && $_cg_arg != ./* && $_cg_arg != ../* ]] && continue
            if _cg_resolve "$_cg_arg"; then
              case $REPLY in
                "$_cg_home/Library/CloudStorage" | "$_cg_home/Library/CloudStorage/"* | \
                "$_cg_home/Library/Mobile Documents" | "$_cg_home/Library/Mobile Documents/"*)
                  printf 'cloud-guard: refusing FileProvider path %s -> %s (set CLOUD_GUARD_ALLOW=1 to override)\n' \
                    "$_cg_arg" "$REPLY" >&2
                  exit 2
                  ;;
              esac
            fi
          done
          unset -f _cg_resolve
          unset _cg_home _cg_end_opts _cg_arg REPLY
        fi
      '';

      rsyncLocal = pkgs.writeShellApplication {
        name = "rsync-local";
        text = ''
          ${cloudGuard}
          exec ${lib.getExe pkgs.rsync} ${if isDarwin then "-aHAXNS" else "-aHAXS"} \
            --checksum-choice=xxh3 --info=progress2 --partial "$@"
        '';
      };

      rsyncVps = pkgs.writeShellApplication {
        name = "rsync-vps";
        text = ''
          ${cloudGuard}
          # Omit -N (crtimes) and -A (macOS NFSv4 ACLs) across macOS -> Linux transfers
          exec ${lib.getExe pkgs.rsync} -aHXS --compress --compress-choice=zstd \
            --checksum-choice=xxh3 --info=progress2 --partial "$@"
        '';
      };

      # Evicts hydrated FileProvider items back to APFS dataless (0x40000060, 0 B allocated) on macOS 27
      cloudEvict = pkgs.writeShellScriptBin "cloud-evict" ''
        if [ "$#" -eq 0 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
          printf 'usage: cloud-evict <path> [path...]\n' >&2
          if [ "$#" -eq 0 ]; then exit 2; else exit 0; fi
        fi
        exec /usr/bin/osascript -l JavaScript - "$@" <<'JXA'
        ObjC.import("Foundation");
        ObjC.import("stdlib");
        function run(argv) {
          const fm = $.NSFileManager.defaultManager;
          let rc = 0;
          for (const raw of argv) {
            const p = $(raw).stringByExpandingTildeInPath.js;
            const url = $.NSURL.fileURLWithPath(p);
            const err = $();
            if (!fm.evictUbiquitousItemAtURLError(url, err)) {
              const msg = err.localizedDescription ? err.localizedDescription.js : "unknown error";
              $.NSFileHandle.fileHandleWithStandardError.writeData(
                $(`cloud-evict: ''${url.path.js}: ''${msg}\n`).dataUsingEncoding($.NSUTF8StringEncoding)
              );
              rc = 1;
            }
          }
          if (rc !== 0) $.exit(rc);
        }
        JXA
      '';
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local.rclone.package = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = rclonePkg;
      };

      # --- [DEFINITIONS]

      config.local.redeploy.cleaners.rclone = {
        tier = "fast";
        unlessRunning = "rclone";
        prune = {
          "${cacheDir}/vfs" = 14;
          "${cacheDir}/vfsMeta" = 14;
          "${nfsCacheDir}" = 14;
        };
      };

      # --- [PACKAGES]

      config.home.packages = [
        rclonePkg
        rsyncLocal
        rsyncVps
      ]
      ++ lib.optional canMount rcloneMount
      ++ lib.optional isDarwin cloudEvict;

      # --- [COMPLETION]

      config.local.carapace.specs.rclone-mount = lib.mkIf canMount {
        name = "rclone-mount";
        description = "Mount and unmount rclone remotes on demand";
        commands = [
          {
            name = "up";
            aliases = [ "mount" ];
            description = "Mount a remote";
            flags = {
              "--ro" = "Mount read-only";
              "--read-only" = "Mount read-only";
              "--daemon" = "Run mount in the background";
            }
            // lib.optionalAttrs isDarwin {
              "--fskit" = "Use macOS FSKit backend (caveat: setxattr ENOSYS on Finder copies)";
            };
          }
          {
            name = "down";
            aliases = [ "umount" ];
            description = "Unmount a mounted remote";
          }
          {
            name = "list";
            aliases = [ "ls" ];
            description = "List active rclone mounts";
          }
        ];
      };
    };
}
