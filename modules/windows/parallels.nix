{ config, site, ... }:
let
  inherit (config.local.manifest.pins) rhino-sdk-dotnet;
  guests =
    lib: config: launched:
    lib.filterAttrs (
      _: row: row.modality == "vm-parallels" && launched row.launchHost
    ) config.local.site.hosts;
  scripts = "\\\\Mac\\${site.workspace.directory}\\${site.workspace.flakeRepository}\\modules\\windows";
in
{
  flake.modules.homeManager = {

    # --- [SESSION] ----------------------------------------------------------------------

    base =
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
        home.packages = lib.mapAttrsToList (
          vm: row:
          pkgs.writeShellApplication {
            name = vm;
            runtimeInputs = [
              pkgs.jq
              pkgs.openssh
            ];
            runtimeEnv = {
              inherit vm;
              launch = lib.optionalString (row.launchHost != host.name) row.launchHost;
              major = lib.versions.major rhino-sdk-dotnet.version;
              session = "${scripts}\\session.ps1";
            };
            text = lib.readFile ./session.sh;
          }
        ) (guests lib config (launcher: launcher == host.name || lib.elem "agent-host" host.roles));
      };

    # --- [SETUP] ------------------------------------------------------------------------

    darwin =
      {
        config,
        lib,
        pkgs,
        ...
      }:
      let
        app = config.local.applications.parallels.path;
        settings = row: ''
          cpus|${toString row.guest.cores}|Hardware.cpu.cpus
          memsize|${toString row.guest.memory}|Hardware.memory.size
          videosize|auto|Hardware.video.automatic-video-memory
          3d-accelerate|highest|Hardware.video.3d-acceleration
          vertical-sync|on|Hardware.video.vertical-sync
          high-resolution|on|Hardware.video.high-resolution
          high-resolution-in-guest|on|Hardware.video.high-resolution-in-guest
          native-scaling-in-guest|on|Hardware.video.native-scaling-in-guest
          nested-virt|off|Optimization.Nested virtualization
          faster-vm|on|Optimization.Faster virtual machine
          disable-winlogo|on|Optimization.Disabled Windows logo
          auto-compress|on|Optimization.Auto compress virtual disks
          longer-battery-life|off|Optimization.Longer battery life
          battery-status|off|Optimization.Show battery status
          startup-view|headless|Startup and Shutdown.Startup view
          on-window-close|keep-running|Startup and Shutdown.On window close
          pause-idle|off|Startup and Shutdown.Pause idle
          fullscreen-optimize-for-games|on|Fullscreen.Optimize for games
          auto-switch-fullscreen|off|Coherence.Auto-switch to full screen
          auto-share-camera|off|USB and Bluetooth.Automatic sharing cameras
          sync-host-printers|off|Print Management.Synchronize with host printers
          share-host-location|off|Advanced.Share host location
          show-dev-tools|on|Advanced.Show developer tools
          shared-cloud|off|Miscellaneous Sharing.Shared cloud
          smart-mount|off|SmartMount.enabled
          sh-app-host-to-guest|off|Shared Applications.Host-to-guest apps sharing
          sh-app-guest-to-host|off|Shared Applications.Guest-to-host apps sharing
          shf-guest|off|Guest Shared Folders.enabled
          shared-profile|on|Shared Profile.enabled
          shared-profile-use-desktop|off|Shared Profile.Use desktop
          shared-profile-use-documents|off|Shared Profile.Use documents
          shared-profile-use-downloads|on|Shared Profile.Use downloads
          shared-profile-use-pictures|off|Shared Profile.Use pictures
          shared-profile-use-music|off|Shared Profile.Use music
          shared-profile-use-movies|off|Shared Profile.Use movies
        '';
        plan = pkgs.writeText "plan.jq" ''
          def row($halt; $arguments): "\($halt)\t\($arguments | @sh)";
          def name: split("/") | last;
          .[0] as $vm | $vm."Host Shared Folders" as $hosted
          | (($settings | split("\n")[] | select(. != "") | split("|")) as [$flag, $value, $path]
            | $vm | getpath($path | split("."))
            | ({"true": "on", "false": "off"}[tostring] // tostring | rtrimstr("Mb"))
            | select(. != ({auto: "on"}[$value] // $value))
            | row($path | test("^(Hardware|Optimization)\\."); ["--\($flag)", $value])),
          ($vm.Hardware
            | (select(has("cdrom0")) | row(true; ["--device-del", "cdrom0"])),
              (select(has("hdd1") | not) | row(true; ["--device-add", "hdd", "--type", "expand", "--size", $disk, "--iface", "sata"]))),
          (select(any($ARGS.positional[]; $hosted[name] == null)) | row(false; ["--shf-host", "on"])),
          ($ARGS.positional[] | . as $path | name as $name | $hosted[$name]
            | select(. != {enabled: true, path: $path, mode: "rw"})
            | row(false; ["--shf-host-\({"null": "add"}[tostring] // "set")", $name, "--path", $path, "--mode", "rw", "--enable"]))
        '';
      in
      {
        home.packages = lib.mapAttrsToList (
          vm: row:
          pkgs.writeShellApplication {
            name = "${vm}-setup";
            meta.description = "Converge the ${vm} Parallels VM and the guest inside it";
            runtimeInputs = [
              pkgs.jq
              pkgs.openssh
            ];
            runtimeEnv = {
              inherit app vm;
              disk = row.guest.disk;
              script = "${scripts}\\converge.ps1";
              settings = settings row;
              tokenFile = config.programs.onepassword-secrets.tokenFile;
            };
            text = ''
              shopt -s nullglob
              prl() { "$app/Contents/MacOS/prlctl" "$@"; }
              info() { prl list -i -j "$vm"; }
              converge() { ssh -o BatchMode=yes -o ConnectTimeout=5 "''${route[@]}" "$vm" "$@"; }
              state() {
                case "''${ info | jq -r '.[0].State'; }/$1" in
                  running/stopped) prl stop "$vm" ;;
                  stopped/running) prl start "$vm" ;;
                  suspended/* | paused/*) prl resume "$vm" && state "$1" ;;
                esac
              }

              # --- [MACHINE]

              prl list >/dev/null 2>&1 || open -g "$app"
              until prl list >/dev/null 2>&1; do ((SECONDS < 120)) || exit 69; sleep 1; done
              folders=()
              for folder in "$HOME/${site.workspace.directory}" "$HOME/Documents" "$HOME/MEGA" "$HOME"/Library/CloudStorage/*; do
                [[ ! -d $folder ]] || folders+=("$folder")
              done
              mapfile -t plan < <(info | jq -r --arg settings "$settings" --arg disk "$disk" -f ${plan} --args "''${folders[@]}")
              wait "$!"
              [[ "''${plan[*]}" != *true$'\t'* ]] || state stopped
              for row in "''${plan[@]}"; do eval "prl set \"\$vm\" ''${row#*$'\t'}"; done
              state running

              # --- [GUEST]

              route=()
              converge exit </dev/null || {
                deadline=$((SECONDS + 300))
                until address=''${ info | jq -er 'first(.[0].Network.ipAddresses[]? | select(.type == "ipv4").ip)'; }; do
                  ((SECONDS < deadline)) || exit 69
                  sleep 2
                done
                prl exec "$vm" powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$script" </dev/null
                route=(-o HostName="$address" -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o GlobalKnownHostsFile=/dev/null -o LogLevel=ERROR)
              }
              token=''${OP_SERVICE_ACCOUNT_TOKEN-}
              [[ -n $token || ! -r $tokenFile ]] || token=$(<"$tokenFile")
              converge powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$script" -Hostname "$vm" <<<"$token"
            '';
          }
        ) (guests lib config (launcher: launcher == config.local.host.name));
      };
  };
}
