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
          name: peer: {
            type = "sftp";
            # External ssh enforces /etc/ssh/ssh_known_hosts; omit restated/ignored known_hosts_file
            ssh = "${sshBin} ${peer.sshUser}@${name}";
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
      // lib.optionalAttrs (network.services ? storage) (
        let
          svc = network.services.storage;
        in
        {
          storage = {
            type = "s3";
            provider = "Other";
            region = "us-east-1";
            # Omit restated force_path_style (provider = "Other" defaults to path-style)
            endpoint =
              if (svc.health.tailnetHost or null) != null && (svc.tailnetPort or null) != null then
                "http://${hosts.${svc.health.tailnetHost}.fqdn}:${toString svc.tailnetPort}"
              else
                svc.url;
          };
        }
      )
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
          mount_target() {
            local s=''${1%:}
            REPLY="$mount_root/''${s//[^A-Za-z0-9._-]/-}"
          }
          sub=''${1:-}
          case $sub in
            -h | --help) usage; exit 0 ;;
            list | ls)
              while IFS= read -r line; do
                case $line in
                  *"$mount_root"* | *fuse.rclone*) printf '%s\n' "$line" ;;
                esac
              done < <(${if isDarwin then "/sbin/mount" else "mount"})
              wait "$!"
              ;;
            down | umount)
              target=''${2:?missing mount target}
              [[ $target == /* ]] || {
                mount_target "$target"
                target=$REPLY
              }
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
              mount_target "$spec"
              safe=''${REPLY##*/}
              mp=''${2:-$REPLY}
              [[ -d $mp ]] || mkdir -p -- "$mp"
              ${
                if isDarwin then
                  ''
                    vfs_args=(
                      --vfs-cache-mode=full
                      --vfs-cache-max-size=4G
                      --vfs-cache-min-free-space=10G
                      --noapplexattr
                    )
                    case $fskit in
                      1)
                        # Opt-in macOS 27 FSKit backend (caveat: setxattr ENOSYS breaks Finder copies of xattr files)
                        mount_args=(mount -o backend=fskit --volname "$safe" "''${vfs_args[@]}")
                        ;;
                      0)
                        [[ -d $nfs_cache_dir ]] || mkdir -p -- "$nfs_cache_dir"
                        # Omit --volname (invalid on nfsmount) and restated dir-cache/poll/max-age defaults
                        mount_args=(
                          nfsmount
                          "''${vfs_args[@]}"
                          --nfs-cache-type=disk
                          --nfs-cache-dir="$nfs_cache_dir"
                        )
                        ;;
                    esac
                    (( ! daemon )) || exec ${lib.getExe rclonePkg} "''${mount_args[@]}" "''${extra[@]}" -- "$spec" "$mp"
                    rclone_pid=""
                    cleanup() {
                      local rc=$?
                      trap - EXIT INT TERM
                      # Unmount NFS cleanly before terminating rclone to prevent Finder's interrupted-connection modal
                      /sbin/umount "$mp" 2>/dev/null || :
                      [[ -z $rclone_pid ]] || ! kill -0 "$rclone_pid" 2>/dev/null || {
                        kill -TERM "$rclone_pid" 2>/dev/null || :
                        wait "$rclone_pid" 2>/dev/null || :
                      }
                      return "$rc"
                    }
                    trap cleanup EXIT
                    trap 'exit $((128 + BASH_TRAPSIG))' INT TERM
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

      # realpath -m guard preventing FileProvider hydration via ~/OneDrive* / ~/* - Google Drive symlinks
      cloudGuard = lib.optionalString isDarwin ''
        case ''${CLOUD_GUARD_ALLOW:-0} in
          1) ;;
          *)
            _cg_home=${lib.escapeShellArg config.home.homeDirectory}
            _cg_end_opts=0
            for _cg_arg in "$@"; do
              case $_cg_end_opts:$_cg_arg in
                0:--) _cg_end_opts=1; continue ;;
                0:-*) continue ;;
              esac
              [[ $_cg_arg == *:* && $_cg_arg != /* && $_cg_arg != ./* && $_cg_arg != ../* ]] && continue
              _cg_real=''${ ${lib.getExe' pkgs.coreutils "realpath"} -m -- "$_cg_arg" 2>/dev/null; } || continue
              case $_cg_real in
                "$_cg_home/Library/CloudStorage" | "$_cg_home/Library/CloudStorage/"* | \
                "$_cg_home/Library/Mobile Documents" | "$_cg_home/Library/Mobile Documents/"*)
                  printf 'cloud-guard: refusing FileProvider path %s -> %s (set CLOUD_GUARD_ALLOW=1 to override)\n' \
                    "$_cg_arg" "$_cg_real" >&2
                  exit 2
                  ;;
              esac
            done
            unset _cg_home _cg_end_opts _cg_arg _cg_real
            ;;
        esac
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
        case $#:''${1-} in
          0:*) printf 'usage: cloud-evict <path> [path...]\n' >&2; exit 2 ;;
          *:-h | *:--help) printf 'usage: cloud-evict <path> [path...]\n' >&2; exit 0 ;;
        esac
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
