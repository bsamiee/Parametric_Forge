{
  fileProviderDirectories,
  lib,
  siteOptions,
  ...
}:
let

  # --- [REMOTE_ENV] ---------------------------------------------------------------------

  remoteEnvOf =
    remotes:
    lib.concatMapAttrs (
      name: attrs:
      let
        prefix = "RCLONE_CONFIG_${lib.toUpper name}_";
      in
      lib.mapAttrs' (k: lib.nameValuePair "${prefix}${lib.toUpper k}") attrs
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
      inherit (network.tailnet) taildrive;

      # --- [PATHS]

      # HM programs.ssh.package defaults to null on Linux; always pin Nix OpenSSH
      sshBin = lib.getExe' (lib.defaultTo pkgs.openssh config.programs.ssh.package) "ssh";
      cacheDir = "${config.xdg.cacheHome}/rclone";
      cloudRoots =
        lib.concatMap
          (prefix: map (dir: "${prefix}${config.home.homeDirectory}/${dir}") fileProviderDirectories)
          [
            ""
            "/System/Volumes/Data"
          ];

      # --- [FILE_PROVIDER]

      guardCloudPath = lib.optionalString isDarwin ''
        guard_cloud_path() {
          [[ ''${CLOUD_GUARD_ALLOW:-0} != 1 ]] || return 0
          local -l path=$1 root
          for root in ${lib.escapeShellArgs cloudRoots}; do
            [[ $path == "$root" || $path == "$root/"* ||
               ( ''${2-} == tree && $root == "''${path%/}/"* ) ]] || continue
            printf 'cloud-guard: refusing path %q that covers FileProvider content (set CLOUD_GUARD_ALLOW=1 to override)\n' "$1" >&2
            return 2
          done
        }
      '';

      # --- [REMOTES]

      # These commands are available on managed NixOS peers. Environment remotes cannot persist discovery.
      sftpChecksums = [
        "md5"
        "sha1"
        "sha256"
      ];
      peerRemotes =
        removeAttrs hosts [ host.name ]
        |> lib.filterAttrs (_: peer: peer.class == "nixos" && lib.elem "server" peer.roles)
        |> lib.mapAttrs (
          name: _:
          {
            type = "sftp";
            # OpenSSH resolves the alias, selects its user and reuses the connection.
            ssh = "${sshBin} -oBatchMode=yes ${name}";
            shell_type = "unix";
            hashes = lib.concatStringsSep "," sftpChecksums;
          }
          // lib.genAttrs' sftpChecksums (hash: lib.nameValuePair "${hash}sum_command" "${hash}sum")
        );

      storage = network.services.storage;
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
          endpoint = lib.defaultTo storage.url storage.tailnetUrl;
        };
      }
      // lib.optionalAttrs (taildrive.enable && taildrive.name != null) {
        taildrive = {
          type = "webdav";
          url = "http://100.100.100.100:8080/${taildrive.name}";
          vendor = "other";
        };
      };

      rclonePkg = pkgs.wrapped.rclone.wrap {
        inherit cacheDir;
        secretEnvFile = secrets.rcloneEnv;
        remotes = peerRemotes // cloudRemotes;
      };

      # --- [RCLONE_MOUNT]

      # Darwin's mount(8) output quotes neither field and can query a dead filesystem.
      mountId = pkgs.stdenv.mkDerivation {
        name = "mount-id";
        src = pkgs.writeText "mount-id.c" ''
          #include <stdio.h>
          #include <string.h>
          #include <sys/mount.h>

          int main(int argc, char **argv) {
            if (argc != 2) return 2;
            struct statfs *table;
            int count = getmntinfo(&table, MNT_NOWAIT);
            if (count == 0) { perror("getmntinfo"); return 2; }
            for (int i = 0; i < count; i++) {
              if (strcmp(table[i].f_mntonname, argv[1]) == 0) {
                printf("%d:%d\n", table[i].f_fsid.val[0], table[i].f_fsid.val[1]);
              }
            }
          }
        '';
        dontUnpack = true;
        buildCommand = ''
          mkdir -p "$out/bin"
          "$CC" -Wall -Wextra -Werror "$src" -o "$out/bin/mount-id"
        '';
      };

      rcloneMount = pkgs.writeShellApplication {
        name = "rclone-mount";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.flock
          pkgs.jq
        ]
        ++ lib.optional (!isDarwin) pkgs.util-linuxMinimal;
        text = ''
          shopt -s inherit_errexit lastpipe nullglob
          umask 077
          state=${lib.escapeShellArg "${config.xdg.stateHome}/rclone/mounts"}
          cache=${lib.escapeShellArg cacheDir}
          rclone=${lib.escapeShellArg (lib.getExe rclonePkg)}
          export PATH=${if isDarwin then "/sbin:/usr/sbin" else "/run/wrappers/bin"}:$PATH

          usage() {
            printf '%s\n' 'usage: rclone-mount up [--ro] [--daemon]${lib.optionalString isDarwin " [--fskit]"} <remote[:path]> [dir]' \
              '       rclone-mount down <remote[:path]|mountpoint>' '       rclone-mount list [--json]'
          }
          fail() { printf 'rclone-mount: %s\n' "$1" >&2; return "''${2:-1}"; }
          spec_of() { REPLY=$1; [[ $REPLY == *:* ]] || REPLY+=:; }
          hash() { printf '%s' "$1" | sha256sum | IFS=' ' read -r REPLY _; }
          mount_id() {
            ${
              if isDarwin then
                ''${mountId}/bin/mount-id "$1"''
              else
                ''
                  findmnt --kernel=listmount --json --list --output TARGET,UNIQ-ID |
                    jq -r --arg target "$1" '.filesystems[] | select(.target == $target) | .["uniq-id"]'
                ''
            }
          }
          ${guardCloudPath}

          unmounted() {
            local observed
            observed=''${ mount_id "$1"; } || return
            [[ ! $observed ]] || fail "mountpoint already in use: $1"
          }

          # The kernel can retain a mount after its owner exits.
          mounted() {
            local row observed status
            local -a fields
            for row in "$cache"/mount-state/*/mount.json; do
              jq --raw-output0 '.target, .id' "$row" | mapfile -d "" -t fields || return
              observed=''${ mount_id "''${fields[0]}"; } || return
              [[ $observed == "''${fields[1]}" ]] || continue
              status=orphaned
              flock -n -E 75 "''${row%/*}/lock" true || case $? in
                75) status=mounted ;;
                *) return ;;
              esac
              jq -c --arg state "$status" '. + {$state}' "$row" || return
            done
          }

          unmount() {
            local observed
            observed=''${ mount_id "$1"; } || return
            [[ $observed == "$2" ]] || fail "mount identity changed at $1" || return
            ${if isDarwin then "/sbin/umount" else "/run/wrappers/bin/fusermount3 -u"} -- "$1"
          }
          down() {
            local query=$1 path spec
            local -a selected
            realpath --zero --canonicalize-missing --no-symlinks -- "$query" | IFS= read -r -d "" path || return
            spec=''${| spec_of "$query"; }
            spec=''${| hash "$spec"; } || return
            mounted | jq -es --raw-output0 --arg path "$path" --arg spec "$spec" '
              [.[] | select(.target == $path or .requested == $path or .spec == $spec)]
              | ((select(length == 1) | first)
                 // error("expected one managed mount; use list and its mountpoint"))
              | .target, .id
            ' | mapfile -d "" -t selected || return
            unmount "''${selected[@]}"
          }
          lock_mounts() {
            mkdir -p -- "$state"
            exec {gate}>"$state/operations.lock"
            flock "$gate"
          }

          case ''${1-} in
            -h | --help) usage; exit ;;
            up | mount) shift ;;
            list | ls)
              shift
              case $#:''${1-} in
                0:) format='sort_by(.target)[] | "\(.name) on \(.target)\({orphaned: " (orphaned)"}[.state] // "")"' ;;
                1:--json) format='sort_by(.target)' ;;
                *) usage >&2; exit 2 ;;
              esac
              lock_mounts
              mounted | jq -rs "$format"
              exit ;;
            down | umount)
              shift
              (($# == 1)) || { usage >&2; exit 2; }
              lock_mounts
              down "$1"
              exit ;;
            *) usage >&2; exit 2 ;;
          esac

          mode=rw background="" mount=${if isDarwin then "nfsmount" else "mount"}
          while (($#)); do
            case $1 in
              -h | --help) usage; exit ;;
              --ro | --read-only) mode=ro ;;
              --daemon) background=1 ;;
              ${lib.optionalString isDarwin "--fskit) mount=mount ;;"}
              --) shift; break ;;
              -*) fail "unknown option $1" 2; exit ;;
              *) break ;;
            esac
            shift
          done
          (($# >= 1 && $# <= 2)) || { usage >&2; exit 2; }
          spec=''${| spec_of "$1"; }
          spec_id=''${| hash "$spec"; }
          name=''${spec#:}
          name=''${name%%[:,]*}
          safe=''${name//[^a-zA-Z0-9._-]/-}
          leaf="''${safe:0:40}~''${spec_id:0:16}"
          [[ $spec =~ ^[a-z0-9][a-z0-9._-]{0,39}:$ ]] && leaf=''${spec%:}
          operand=''${2:-$cache/mounts/$leaf}
          realpath --zero --no-symlinks --canonicalize-missing -- "$operand" | IFS= read -r -d "" requested
          unmounted "$requested"
          realpath --zero --canonicalize-missing -- "$operand" | IFS= read -r -d "" target
          ${lib.optionalString isDarwin ''guard_cloud_path "$target"''}
          startup_timeout=60
          timeout "$startup_timeout" "$rclone" backend features -- "$spec" |
            jq -e --raw-output0 '
              (.Name | select(type == "string" and test("^[^/]+$")) // error("missing filesystem name")),
              ((select(.Features.IsLocal) | .Root) // "")
            ' | mapfile -d "" -t backend || fail "cannot inspect the filesystem for $name" "$?"
          if [[ ''${backend[1]} ]]; then
            realpath --zero --canonicalize-missing -- "''${backend[1]}" | IFS= read -r -d "" local_root
            ${lib.optionalString isDarwin ''guard_cloud_path "$local_root" tree''}
            [[ ''${target%/}/ != "''${local_root%/}/"* && ''${local_root%/}/ != "''${target%/}/"* ]] ||
              fail "the local source and mountpoint overlap: $local_root and $target"
          fi

          lock_mounts
          unmounted "$target"
          mkdir -p -- "$target"
          ${lib.optionalString isDarwin ''
            target=$(/bin/realpath "$target" && printf '\1')
            target=''${target%$'\n\1'}
            guard_cloud_path "$target"
          ''}
          # rclone's cache uses the resolved Fs.Name(), including for alias backends.
          slot="$cache/mount-state/$mode-''${backend[0]}"
          mkdir -p -- "$slot"
          exec {owner}>"$slot/lock" {mountpoint}<"$target"
          flock -n "$owner" || fail "the VFS cache for $name is already in use"
          flock -n "$mountpoint" || fail "mountpoint is starting or in use: $target"
          unmounted "$target"
          empty=''${ find "$target" -mindepth 1 -maxdepth 1 -printf . -quit; }
          [[ ! $empty ]] || fail "mountpoint is not empty: $target"
          if [[ -f $slot/mount.json ]]; then
            jq --raw-output0 '.target, .id' "$slot/mount.json" | mapfile -d "" -t previous
            observed=''${ mount_id "''${previous[0]}"; }
            [[ $observed != "''${previous[1]}" ]] || fail "unmount ''${previous[0]} before reusing the VFS cache for $name"
          fi
          args=("$mount" --daemon=false --vfs-cache-mode=full --vfs-cache-max-size=4G --vfs-cache-min-free-space=10G)
          cache_path=$cache
          [[ $mode == rw ]] || { cache_path+=/read-only; args+=(--read-only); }
          ${lib.optionalString isDarwin ''
            case $mount:$mode in
              mount:*) args+=(-o backend=fskit --volname "$safe") ;;
              nfsmount:ro) args+=(-o ro) ;;
            esac
          ''}
          args+=("--cache-dir=$cache_path" -- "$spec" "$target")

          # The process retains both locks in its own group while other mount operations proceed.
          interrupted=
          trap 'interrupted=$((128 + BASH_TRAPSIG))' INT TERM HUP
          set -m
          if [[ $background ]]; then
            "$rclone" "''${args[@]}" {gate}>&- </dev/null >"$slot/mount.log" 2>&1 &
          else
            "$rclone" "''${args[@]}" {gate}>&- &
          fi
          child=$!
          set +m
          exec {owner}>&- {mountpoint}>&-
          flock -u "$gate"

          deadline=$((BASH_MONOSECONDS + startup_timeout))
          while id=''${ mount_id "$target"; } && [[ ! $id ]]; do
            if [[ $interrupted ]] || (( BASH_MONOSECONDS >= deadline )); then
              kill -TERM %+ 2>/dev/null || :
              [[ $interrupted ]] || fail "mount timed out: $target''${background:+; see $slot/mount.log}" 75
              exit "$interrupted"
            fi
            flock -w .1 -E 75 "$slot/lock" true || case $? in 75) continue ;; *) exit ;; esac
            status=1
            wait "$child" || status=$?
            fail "rclone exited before mounting $target''${background:+; see $slot/mount.log}" "$status"
          done
          [[ $id && $id != *$'\n'* ]] || fail "cannot identify the mount at $target"
          flock "$gate"
          jq -n --arg target "$target" --arg requested "$requested" --arg spec "$spec_id" \
            --arg name "''${name:-rclone}" --arg id "$id" '$ARGS.named' >"$slot/mount.tmp"
          mv -f -- "$slot/mount.tmp" "$slot/mount.json"
          if [[ $interrupted ]]; then
            unmount "$target" "$id"
            exit "$interrupted"
          fi
          flock -u "$gate"
          if [[ $background ]]; then
            disown "$child"
            exit 0
          fi
          trap '
            flock "$gate"
            if unmount "$target" "$id"; then interrupted=$((128 + BASH_TRAPSIG)); fi
            flock -u "$gate"
          ' INT TERM HUP
          until wait "$child"; do
            status=$?
            [[ ! $interrupted ]] || exit "$interrupted"
            kill -0 "$child" 2>/dev/null || exit "$status"
          done
          exit "''${interrupted:-0}"
        '';
      };

      # --- [CLOUD_TOOLS]

      cloudGuard = lib.optionalString isDarwin ''
        ${guardCloudPath}

        if [[ ''${CLOUD_GUARD_ALLOW:-0} != 1 ]]; then
          # Apply the absolute excludes on both sides, including with --delete-excluded.
          filters+=(
            ${lib.escapeShellArgs (
              map (
                root:
                let
                  pattern = lib.stringAsChars (
                    char:
                    let
                      lower = lib.toLower char;
                      upper = lib.toUpper char;
                    in
                    if lower == upper then char else "[${lower}${upper}]"
                  ) (lib.escape [ "\\" "*" "?" "[" ] root);
                in
                "--filter=-sr/ ${pattern}/***"
              ) cloudRoots
            )}
          )
          after_options=0
          local_operands=()
          for arg in "$@"; do
            if (( ! after_options )); then
              [[ $arg != -- ]] || { after_options=1; continue; }
              if [[ $arg == --@(copy-links|copy-dirlinks|copy-unsafe-links|keep-dirlinks|no-implied-dirs|no-i-d) ||
                    $arg =~ ^-[^fBeTM@-]*[LkK] ]]; then
                printf 'cloud-guard: following symlinks needs CLOUD_GUARD_ALLOW=1\n' >&2
                exit 2
              fi
              [[ $arg != -* ]] || continue
            fi
            # Rsync interprets a colon before the first slash as a remote separator.
            [[ $arg == *:* && ''${arg%%:*} != */* ]] && continue
            local_operands+=("$arg")
          done
          if (( ''${#local_operands[@]} )); then
            ${lib.getExe' pkgs.coreutils "realpath"} --zero --canonicalize-missing -- "''${local_operands[@]}" |
              while IFS= read -r -d "" real; do guard_cloud_path "$real"; done
          fi
        fi
      '';

      rsyncProfiles = {
        rsync-local = {
          description = "Copy local files with filesystem metadata";
          flags = if isDarwin then "-aHAXNS" else "-aHAXS";
        };
        # Linux and macOS don't share an ACL format. Each receives xattrs its filesystem supports.
        rsync-vps = {
          description = "Copy files with resumable rsync over SSH";
          flags = "-aHXSz";
        };
      };
      rsyncPackages = lib.mapAttrsToList (
        name: profile:
        pkgs.writeShellApplication {
          inherit name;
          text = ''
            filters=()
            ${cloudGuard}
            [[ ! -t 1 ]] || filters+=(--info=progress2)
            export RSYNC_RSH="''${RSYNC_RSH:-${sshBin}}"
            export RSYNC_PARTIAL_DIR="''${RSYNC_PARTIAL_DIR-.rsync-partial}"
            exec ${lib.getExe pkgs.rsync} ${profile.flags} --partial "''${filters[@]}" "$@"
          '';
        }
      ) rsyncProfiles;

      cloudEvict = pkgs.writeShellScriptBin "cloud-evict" ''
        case $#:''${1-} in
          0:*) printf 'usage: cloud-evict <iCloud path> [path...]\n' >&2; exit 2 ;;
          *:-h | *:--help) printf 'usage: cloud-evict <iCloud path> [path...]\n'; exit 0 ;;
        esac
        exec /usr/bin/osascript -l JavaScript - "$@" <<'JXA'
        ObjC.import("Foundation");
        ObjC.import("stdlib");

        function report(path, message) {
          $.NSFileHandle.fileHandleWithStandardError.writeData(
            $(`cloud-evict: ''${path}: ''${message}\n`).dataUsingEncoding($.NSUTF8StringEncoding)
          );
        }

        function run(argv) {
          const fm = $.NSFileManager.defaultManager;
          let rc = 0;
          for (const raw of argv) {
            const p = $(raw).stringByExpandingTildeInPath.js;
            const url = $.NSURL.fileURLWithPath(p).URLByResolvingSymlinksInPath;
            const err = $();
            if (!fm.isUbiquitousItemAtURL(url)) {
              report(p, "use the provider's Remove Download or Free Up Space action in Finder");
              rc = 1;
              continue;
            }
            if (!fm.evictUbiquitousItemAtURLError(url, err)) {
              report(p, err.localizedDescription ? err.localizedDescription.js : "eviction failed");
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

      # --- [PACKAGES]

      config.home.packages = [
        rclonePkg
      ]
      ++ rsyncPackages
      ++ lib.optional canMount rcloneMount
      ++ lib.optional isDarwin cloudEvict;

      # --- [COMPLETION]

      config.local.carapace.specs =
        lib.mapAttrs (_: profile: {
          inherit (profile) description;
          parsing = "disabled";
          completion.positionalany = [ "$carapace.bridge.CarapaceBin([rsync])" ];
        }) rsyncProfiles
        // {
          rclone-mount = lib.mkIf canMount {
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
                  "--fskit" = "Use the macFUSE FSKit backend";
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
                description = "List managed rclone mounts";
                flags."--json" = "Print mount records as JSON";
              }
            ];
          };
        };
    };
}
