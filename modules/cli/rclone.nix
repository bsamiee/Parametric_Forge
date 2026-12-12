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
      cloudRoots =
        lib.concatMap
          (
            prefix:
            map (name: "${prefix}${config.home.homeDirectory}/Library/${name}") [
              "CloudStorage"
              "Mobile Documents"
            ]
          )
          [
            ""
            "/System/Volumes/Data"
          ];

      # --- [REMOTES]

      peerRemotes =
        hosts
        |> lib.filterAttrs (
          name: peer: name != host.name && peer.class == "nixos" && lib.elem "server" peer.roles
        )
        |> lib.mapAttrs (
          name: peer: {
            type = "sftp";
            # External SSH owns host validation and reuses the peer's multiplexed connection.
            ssh = "${sshBin} -oBatchMode=yes ${peer.sshUser}@${name}";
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
            endpoint = lib.defaultTo svc.url (
              lib.mapNullable (authority: "http://${authority}") svc.tailnetAuthority
            );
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
          pkgs.daemonize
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
              '       rclone-mount down <remote[:path]|mountpoint>' '       rclone-mount list'
          }
          fail() { printf 'rclone-mount: %s\n' "$1" >&2; return "''${2:-1}"; }
          hash() { sha256sum < <(printf '%s' "$1") | cut -d ' ' -f 1; }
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
          ${lib.optionalString isDarwin ''
            guard_cloud() {
              local path=$1 root
              local -a roots=(${lib.escapeShellArgs cloudRoots})
              [[ ''${CLOUD_GUARD_ALLOW:-0} == 1 ]] && return 0
              for root in "''${roots[@]}"; do
                [[ ''${path,,} != "''${root,,}" && ''${path,,} != "''${root,,}/"* ]] ||
                  fail "FileProvider path $path; set CLOUD_GUARD_ALLOW=1 to override" || return
              done
            }
          ''}

          # A stopped daemon releases its advisory lock, even if it left a mount behind.
          active() {
            local -a records=("$cache"/mount-state/*/mount.json)
            local -a fields
            local row target id slot observed
            for row in "''${records[@]}"; do
              slot=''${row%/*}
              flock -n -E 75 "$slot/lock" true && continue
              [[ $? == 75 ]] || return
              jq --raw-output0 '.target, .id' "$row" | mapfile -d "" -t fields || return
              target=''${fields[0]} id=''${fields[1]}
              observed=$(mount_id "$target") || return
              [[ $id != "$observed" ]] || cat -- "$row" || return
            done
          }
          down() {
            local query=$1 path spec observed expected=''${2-}
            local -a selected
            realpath --zero --canonicalize-missing --no-symlinks -- "$query" | IFS= read -r -d "" path || return
            spec=$query
            [[ $spec == *:* ]] || spec+=:
            spec=$(hash "$spec") || return
            active | jq -es --raw-output0 --arg path "$path" --arg spec "$spec" --arg expected "$expected" '
              [.[] | select((.target == $path or .spec == $spec) and ($expected == "" or .id == $expected))]
              | if length == 1 then (.[0] | .target, .id) else error("expected one active managed mount; use list and its mountpoint") end
            ' | mapfile -d "" -t selected || return
            observed=$(mount_id "''${selected[0]}") || return
            [[ $observed == "''${selected[1]}" ]] || fail "mount identity changed at ''${selected[0]}" || return
            ${if isDarwin then "/sbin/umount" else "/run/wrappers/bin/fusermount3 -u"} -- "''${selected[0]}"
          }
          lock_mounts() {
            mkdir -p -- "$state"
            exec {gate}>"$state/operations.lock"
            flock "$gate"
          }

          case ''${1-} in
            -h | --help) usage; exit ;;
            up | mount | down | umount | list | ls) sub=$1; shift ;;
            *) usage >&2; exit 2 ;;
          esac
          case $sub in
            list | ls)
              (($# == 0)) || { usage >&2; exit 2; }
              lock_mounts
              active | jq -rs 'sort_by(.target)[] | "\(.name) on \(.target)"'
              exit ;;
            down | umount)
              (($# == 1)) || { usage >&2; exit 2; }
              lock_mounts
              down "$1"
              exit ;;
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
          spec=$1
          [[ $spec == *:* ]] || spec+=:
          spec_id=$(hash "$spec")
          name=''${spec#:}
          name=''${name%%[:,]*}
          safe=''${name//[^a-zA-Z0-9._-]/-}
          leaf="''${safe:0:40}~''${spec_id:0:16}"
          [[ $spec =~ ^[a-z0-9][a-z0-9._-]{0,39}:$ ]] && leaf=''${spec%:}
          realpath --zero --canonicalize-missing -- "''${2:-$cache/mounts/$leaf}" | IFS= read -r -d "" target
          ${lib.optionalString isDarwin ''guard_cloud "$target"''}
          backend=$("$rclone" backend features -- "$spec")
          if jq -e '.Features.IsLocal' <<<"$backend" >/dev/null; then
            local_root=$(jq -er '.Root' <<<"$backend")
            realpath --zero --canonicalize-missing -- "$local_root" | IFS= read -r -d "" local_root
            ${lib.optionalString isDarwin ''guard_cloud "$local_root"''}
            [[ ''${target%/}/ != "''${local_root%/}/"* && ''${local_root%/}/ != "''${target%/}/"* ]] ||
              fail "the local source and mountpoint overlap: $local_root and $target"
          fi

          lock_mounts
          existing=$(mount_id "$target")
          [[ ! $existing ]] || { fail "mountpoint already in use: $target"; exit; }
          mkdir -p -- "$target"
          ${lib.optionalString isDarwin ''
            target=$(/bin/realpath "$target" && printf '\1')
            target=''${target%$'\n\1'}
            guard_cloud "$target"
            existing=$(mount_id "$target")
            [[ ! $existing ]] || { fail "mountpoint already in use: $target"; exit; }
          ''}
          empty=$(find "$target" -mindepth 1 -maxdepth 1 -printf . -quit)
          [[ ! $empty ]] || { fail "mountpoint is not empty: $target"; exit; }

          # rclone's cache uses the resolved Fs.Name(), including for alias backends.
          key=$(jq -er '.Name | select(test("^[^/]+$"))' <<<"$backend")
          slot="$cache/mount-state/$mode-$key"
          mkdir -p -- "$slot"
          args=("$mount" --daemon=false --vfs-cache-mode=full --vfs-cache-max-size=4G --vfs-cache-min-free-space=10G)
          cache_path=$cache
          if [[ $mode == ro ]]; then
            cache_path+=/read-only
            args+=(--read-only)
          fi
          ${lib.optionalString isDarwin ''
            case $mount in
              mount) args+=(-o backend=fskit --volname "$safe") ;;
              nfsmount) args+=(--nfs-cache-type=disk); [[ $mode != ro ]] || args+=(-o ro) ;;
            esac
          ''}
          args+=("--cache-dir=$cache_path" -- "$spec" "$target")

          interrupted=
          trap 'interrupted=$((128 + BASH_TRAPSIG))' INT TERM HUP
          if [[ $background ]]; then
            daemonize -c "$PWD" -l "$slot/lock" -e "$slot/mount.log" "$rclone" "''${args[@]}" {gate}>&-
          else
            exec {owner}>"$slot/lock"
            flock -n "$owner" || { fail "the VFS cache for $name is already in use"; exit; }
            # A separate process group lets the caller handle terminal interrupts via regular unmount.
            set -m
            "$rclone" "''${args[@]}" {gate}>&- &
            child=$!
            set +m
            exec {owner}>&-
          fi
          # rclone's daemon wait is a fixed delay on Darwin. Observe the kernel mount directly.
          id=$(mount_id "$target")
          while [[ ! $id ]]; do
            if flock -w .1 -E 75 "$slot/lock" true; then
              [[ $background ]] || wait "$child"
              fail "rclone exited before mounting $target''${background:+; see $slot/mount.log}"
              exit
            elif [[ $? != 75 ]]; then
              exit 1
            fi
            id=$(mount_id "$target")
          done
          [[ $id != *$'\n'* ]] || { fail "cannot identify the mount at $target"; exit; }
          flock -n -E 75 "$slot/lock" true && { fail "rclone exited while mounting $target"; exit; }
          [[ $? == 75 ]] || exit 1
          jq -n --arg target "$target" --arg spec "$spec_id" --arg name "''${name:-rclone}" --arg id "$id" \
            '$ARGS.named' >"$slot/mount.tmp"
          mv -f -- "$slot/mount.tmp" "$slot/mount.json"
          if [[ $interrupted ]]; then
            down "$target" "$id"
            exit "$interrupted"
          fi
          flock -u "$gate"
          [[ ! $background ]] || exit 0
          trap '
            flock "$gate"
            if down "$target" "$id"; then interrupted=$((128 + BASH_TRAPSIG)); fi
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
        if [[ ''${CLOUD_GUARD_ALLOW:-0} != 1 ]]; then
          roots=(${lib.escapeShellArgs cloudRoots})
          # Absolute rsync filters protect provider directories below broader operands.
          filters+=(
            ${lib.escapeShellArgs (
              lib.concatMap (
                root:
                let
                  escaped = lib.replaceStrings [ "\\" "*" "?" "[" ] [ "\\\\" "\\*" "\\?" "\\[" ] root;
                in
                [
                  "--filter"
                  "H/ ${escaped}/***"
                  "--filter"
                  "P/ ${escaped}/***"
                ]
              ) cloudRoots
            )}
          )
          after_options=0
          shopt -s nocasematch
          for arg in "$@"; do
            if (( ! after_options )); then
              case $arg in
                --) after_options=1; continue ;;
                --copy-links | --copy-dirlinks | --copy-unsafe-links | --keep-dirlinks)
                  printf 'cloud-guard: following symlinks needs CLOUD_GUARD_ALLOW=1\n' >&2
                  exit 2 ;;
                --*) continue ;;
                -*) if [[ $arg =~ ^-[^fBeTM@-]*[LkK] ]]; then
                      printf 'cloud-guard: following symlinks needs CLOUD_GUARD_ALLOW=1\n' >&2
                      exit 2
                    fi
                    continue ;;
              esac
            fi
            # Rsync interprets a colon before the first slash as a remote separator.
            [[ $arg == *:* && ''${arg%%:*} != */* ]] && continue
            real=$(${lib.getExe' pkgs.coreutils "realpath"} -m -- "$arg")
            for root in "''${roots[@]}"; do
              if [[ $real == "$root" || $real == "$root/"* ]]; then
                printf 'cloud-guard: refusing FileProvider path %q (set CLOUD_GUARD_ALLOW=1 to override)\n' "$arg" >&2
                exit 2
              fi
            done
          done
        fi
      '';

      rsyncPackages =
        lib.mapAttrsToList
          (
            name: flags:
            pkgs.writeShellApplication {
              inherit name;
              text = ''
                filters=()
                ${cloudGuard}
                export RSYNC_RSH="''${RSYNC_RSH:-${sshBin}}"
                export RSYNC_PARTIAL_DIR="''${RSYNC_PARTIAL_DIR-.rsync-partial}"
                exec ${lib.getExe pkgs.rsync} ${flags} --checksum-choice=xxh3 --info=progress2 \
                  --partial "''${filters[@]}" "$@"
              '';
            }
          )
          {
            rsync-local = if isDarwin then "-aHAXNS" else "-aHAXS";
            # Linux and macOS don't share an ACL format. Each receives xattrs its filesystem supports.
            rsync-vps = "-aHXS --compress-choice=zstd";
          };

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
            description = "List active rclone mounts";
          }
        ];
      };
    };
}
