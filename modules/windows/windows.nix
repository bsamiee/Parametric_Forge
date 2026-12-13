{ config, ... }:
let
  inherit (config.local.secrets) refs;
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # Tailscale OAuth app that turns one browser consent into a user-owned node
  local.secrets.refs.TAILSCALE_DEVICE_PROVISIONING_SECRET.field = "credential";

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) user;
      app = config.local.applications.parallels or null;
      json = pkgs.formats.json { };
      powertoys = import ./_powertoys.nix { inherit lib; };
      home = "C:\\Users\\${user.username}";
      share = "windows-setup";
      state = "C:\\ProgramData\\${share}";
      paths = lib.mapAttrs (_: file: "${state}\\${file}") {
        taskbar = "taskbar-layout.xml";
        start = "start-pins.json";
      };

      # --- [MACHINE]

      vm = rec {
        name = "Windows 11";
        hostname = lib.toLower (lib.head (lib.splitString " " name));
        # Loopback redirect URI registered on the tailscale-device-provisioning Tailscale OAuth app
        consentPort = 47615;
        # prlctl set flags; a flag the running VM refuses applies after a stop
        settings = {
          cpus = 8;
          memsize = 16384;
          auto-compress = "on";
          battery-status = "off";
          auto-switch-fullscreen = "off";
          startup-view = "fullscreen";
          # Agents reach the guest over sshd, Tailscale and Tools after its Space closes
          on-window-close = "keep-running";
          fullscreen-optimize-for-games = "on";
          fullscreen-gamma-control = "off";
          # Retina pixels with Windows-owned scaling ("More space"), so Parallels Tools stops forcing 200%
          high-resolution = "on";
          high-resolution-in-guest = "on";
          native-scaling-in-guest = "on";
          "3d-accelerate" = "highest";
          vertical-sync = "on";
          videosize = "auto";
          faster-vm = "on";
          adaptive-hypervisor = "on";
          disable-winlogo = "on";
          longer-battery-life = "off";
          nested-virt = "off";
          pause-idle = "off";
          tools-autoupdate = "yes";
          show-dev-tools = "on";
          shf-host = "on";
          shf-host-defined = "off";
          shf-guest = "off";
          shared-profile = "on";
          shared-profile-use-desktop = "off";
          shared-profile-use-documents = "off";
          shared-profile-use-downloads = "on";
          shared-profile-use-pictures = "off";
          shared-profile-use-music = "off";
          shared-profile-use-movies = "off";
          shared-cloud = "off";
          smart-mount = "off";
          sh-app-host-to-guest = "off";
          sh-app-guest-to-host = "off";
          sync-host-printers = "off";
          share-host-location = "off";
          auto-share-camera = "off";
        };
        # Second disk formatted in the guest as a Dev Drive for package caches
        devDrive = {
          sizeMiB = 131072;
          letter = "D";
          label = "Dev";
        };
        # Host folders shared read-write and pinned to Quick Access; globs expand at apply time
        folders = [
          config.local.host.devRoot
          # Mac Documents as a pinned share; Windows Documents stays local for app profiles
          config.xdg.userDirs.documents
          "${config.home.homeDirectory}/Library/CloudStorage/*"
          "${config.home.homeDirectory}/MEGA"
        ];
      };
      # Start and taskbar pins in order: a shortcut link or a packaged app id
      pins = [
        { link = "%APPDATA%\\Microsoft\\Windows\\Start Menu\\Programs\\File Explorer.lnk"; }
        { app = "Microsoft.WindowsTerminal_8wekyb3d8bbwe!App"; }
        { link = "%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\Google Chrome.lnk"; }
        { app = "Agilebits.1Password_amwd9z03whsfe!Agilebits.OnePassword"; }
      ];

      # --- [PACKAGES]

      packages = {
        present = [
          "Microsoft.PowerShell"
          "Microsoft.PowerToys"
          "Microsoft.OpenSSH.Preview"
          "Tailscale.Tailscale"
          "Git.Git"
          "Starship.Starship"
          "Rustlang.Rustup"
          "Ninja-build.Ninja"
          "voidtools.Everything"
          # Versioned installer URLs keep the manifest hash valid, unlike the evergreen Google.Chrome MSI
          "Google.Chrome.EXE"
          "Atuinsh.Atuin"
          # ARM64 MSIX, which the Windows passkey provider requires; the CLI ships x64 only
          "AgileBits.1Password"
          "AgileBits.1Password.CLI"
        ];
        absent = [
          "Microsoft.OneDrive"
          "Microsoft.Outlook"
          "Microsoft.Teams"
        ];
        # Each toolchain row names its manager; WinGet lags Node majors and CMake releases, which Scoop buckets carry
        toolchain = {
          node.scoop = "versions/nodejs{major}";
          cmake.scoop = "main/cmake";
          resvg.scoop = "main/resvg";
          pnpm.winget = "pnpm.pnpm";
          uv.winget = "astral-sh.uv";
          llvm.winget = "LLVM.LLVM";
          cargo-nextest.winget = "nextest.cargo-nextest";
          dotnet.winget = "Microsoft.DotNet.SDK.{major}";
          clangsharp.dotnet = "ClangSharpPInvokeGenerator";
          svg_to_ico.cargo = "svg_to_ico";
        };
        # Language registries carry tools no package manager does; {id} and {version} come from the row
        tools =
          lib.mapAttrs
            (manager: body: script "${manager}/{id}" [ "msvc" "Rustlang.Rustup" ] body.test body.set)
            {
              dotnet = {
                test = "[bool]((dotnet tool list --global) -match '^{id}\\s+{version}\\s')";
                set = "dotnet tool update --global {id} --version {version} --allow-downgrade";
              };
              cargo = {
                test = "[bool]((cargo install --list) -match '^{id} v{version}:')";
                set = "cargo install {id} --version {version} --locked";
              };
            };
        # Scoop's own pre-release channel; units join the document only when a row names Scoop
        # Installer and scoop.cmd run as child console hosts, since both read console colors the DSC host lacks
        scoop = {
          config.scoop_branch = "develop";
          units = [
            (script "scoop" [ "Git.Git" ] "[bool](Get-Command scoop.cmd -ErrorAction Ignore)"
              "pwsh -NoProfile -ExecutionPolicy Bypass -File \\\\Mac\\${share}\\scoop-install.ps1 -RunAsAdmin; $null = $LASTEXITCODE -eq 0 -or $(throw \"Scoop installer exited $LASTEXITCODE\")"
            )
            (script "scoop-apps" [ "scoop" ]
              "$want = (Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps.Name; -not $want.Where({ -not (Test-Path -LiteralPath \"$env:USERPROFILE\\scoop\\apps\\$_\\current\") }) -and [bool]((scoop.cmd status) -match 'Everything is ok')"
              "scoop.cmd import '${scoopfile}'; scoop.cmd update @((Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps.Name)"
            )
          ];
        };
      };
      scoopInstaller = pkgs.fetchurl {
        url = "https://raw.githubusercontent.com/ScoopInstaller/Install/e983215f03f87e63e341337fe106fb5fc9c35bd1/install.ps1";
        hash = "sha256-TS4J3cbeulJo3IEl9SNMFjJ8w/ObEEFy6R/jg4rJxjk=";
      };
      msvc.components = [
        "Microsoft.VisualStudio.Workload.VCTools"
        "Microsoft.VisualStudio.Component.VC.Tools.ARM64"
      ];

      # --- [CONFIGURATION]

      registry = import ./_registry.nix {
        inherit
          lib
          config
          vm
          paths
          home
          ;
      };
      guest = import ./_files.nix {
        inherit
          lib
          pkgs
          config
          paths
          pins
          ;
      };
      # Script units run in the configure process, whose PATH predates the packages it installs
      script = name: dependsOn: test: set: {
        type = "Microsoft.DSC.Transitional/PowerShellScript";
        inherit name dependsOn;
        properties =
          lib.mapAttrs
            (
              _: body:
              "$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User'); ${body}"
            )
            {
              testScript = test;
              setScript = set;
            };
      };
      scoopfile = "\\\\Mac\\${share}\\scoopfile.json";
      configuration = {
        "$schema" =
          "https://raw.githubusercontent.com/PowerShell/DSC/main/schemas/2023/08/config/document.json";
        metadata.winget.processor.identifier = "dscv3";
        resources = [
          {
            type = "Microsoft.WinGet/UserSettingsFile";
            name = "winget";
            properties.settings = {
              installBehavior.preferences.scope = "machine";
              telemetry.disable = true;
              # Delivery Optimization fails some CDN downloads (0x80D02002) in this guest
              network.downloader = "wininet";
              experimentalFeatures = {
                directMSI = true;
                resume = true;
              };
            };
          }
          {
            type = "Microsoft.Windows/Service";
            name = "sshd";
            dependsOn = [ "Microsoft.OpenSSH.Preview" ];
            properties = {
              name = "sshd";
              startType = "Automatic";
              status = "Running";
            };
          }
          (script "experimental-features" [ "Microsoft.PowerShell" ]
            "-not (Get-ExperimentalFeature | Where-Object Enabled -EQ $false)"
            "Get-ExperimentalFeature | Where-Object Enabled -EQ $false | Enable-ExperimentalFeature -Scope CurrentUser"
          )
          # Win11Debloat is idempotent and has no state query, so every apply reruns it in its own console
          (script "win11debloat" [ ] "$false"
            "$run = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \\\\Mac\\${share}\\Win11Debloat\\Win11Debloat.ps1 -Silent -Config \\\\Mac\\${share}\\debloat.json'; $null = $run.ExitCode -eq 0 -or $(throw \"Win11Debloat exited $($run.ExitCode)\")"
          )
          (script "msvc" [ "winget" ]
            ''
              $vswhere = "''${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
              (Test-Path -LiteralPath $vswhere) -and [bool](& $vswhere -products * -requires ${lib.last msvc.components} -property instanceId)
            ''
            "winget install --id Microsoft.VisualStudio.BuildTools --exact --silent --accept-package-agreements --accept-source-agreements --override '--quiet --wait --norestart ${
              lib.concatMapStringsSep " " (c: "--add ${c}") msvc.components
            } --includeRecommended'"
          )
        ]
        ++ powertoys.resources
        ++ lib.concatLists (
          lib.mapAttrsToList (
            keyPath: values:
            lib.mapAttrsToList (valueName: value: {
              type = "Microsoft.Windows/Registry";
              name = "${keyPath}\\${valueName}";
              properties = {
                inherit keyPath valueName;
                valueData =
                  {
                    int.DWord = value;
                    string.String = value;
                  }
                  .${builtins.typeOf value};
              };
            }) values
          ) registry
        );
      };
      setup = {
        inherit (vm) devDrive hostname;
        inherit state;
        capabilitiesAbsent = [ "OpenSSH.Client~~~~0.0.1.0" ];
        files = lib.mapAttrs (target: _: builtins.hashString "sha256" target) guest.files;
        theme = guest.theme.target;
        restartOnChange = {
          "%ProgramData%\\ssh\\sshd_config" = "sshd";
          "%ProgramData%\\Tailscale\\tailscaled-env.txt" = "Tailscale";
        };
        merge = powertoys.merge // {
          "%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json" =
            guest.terminal;
        };
        pins = [ ];
      };
      crlf = name: lines: pkgs.writeText name (lib.concatMapStrings (line: "${line}\r\n") lines);
      fonts = config.local.theme.fonts.package pkgs;
      payload = pkgs.runCommandLocal "windows-setup-payload" { nativeBuildInputs = [ pkgs.unzip ]; } ''
        mkdir -p $out/files $out/fonts
        cp ${./setup.ps1} $out/setup.ps1
        cp ${json.generate "configuration.json" configuration} $out/configuration.json
        cp ${json.generate "setup.json" setup} $out/setup.json
        cp ${json.generate "debloat.json" (import ./_debloat.nix)} $out/debloat.json
        cp ${scoopInstaller} $out/scoop-install.ps1
        cp ${guest.theme.source} $out/windows.theme
        ${lib.concatMapAttrsStringSep "\n" (
          target: source: "cp -L ${source} $out/files/${setup.files.${target}}"
        ) guest.files}
        unzip -q ${
          pkgs.fetchurl {
            url = "https://github.com/Raphire/Win11Debloat/releases/download/2026.12.09/Win11Debloat.zip";
            sha256 = "6bf14f2dbb1a243ced370064f99a7f5505a5b31f05c7e9903611e475d0e2ed45";
          }
        } -d release || (($? == 1)) # Release zip uses backslash separators, which unzip converts with a warning
        mv release/*/ $out/Win11Debloat
        # Task entry points; the exit file carries the full exit code prlctl exec truncates
        cp ${
          crlf "setup.cmd" [
            "@echo off"
            "set here=%~dp0"
            "call :apply %1 > ${state}\\setup.log 2>&1"
            "> ${state}\\exit echo %errorlevel%"
            "exit /b"
            ":apply"
            "winget configure %1 --file %here%configuration.winget --accept-configuration-agreements --disable-interactivity"
            "if not \"%1\"==\"\" exit /b %errorlevel%"
            "set configured=%errorlevel%"
            "taskkill /f ${lib.concatMapStringsSep " " (exe: "/im ${exe}") powertoys.processes} >nul 2>&1"
            "%LOCALAPPDATA%\\Microsoft\\WindowsApps\\pwsh.exe -NoProfile -ExecutionPolicy Bypass -File %here%setup.ps1 -Configured %configured%"
          ]
        } $out/setup.cmd
        cp ${crlf "plan.cmd" [ "@call %~dp0setup.cmd test" ]} $out/plan.cmd
        cp ${fonts}/share/fonts/truetype/* ${fonts}/share/windows/fonts.json $out/fonts/
      '';
      prlctl = "${app.path}/Contents/MacOS/prlctl";
      # Toolchain rows expand to one row per version; a row without a manager stops the apply
      rows = pkgs.writeText "rows.jq" ''
        $packages[0].toolchain as $managers
        | [to_entries[] | .key as $row
          | ($managers[$row] // error("windows-setup: no manager for toolchain row \($row)") | to_entries[0]) as {key: $manager, value: $pattern}
          | (.value | arrays[], strings) as $version
          | {$manager, id: ($pattern | sub("\\{major\\}"; $version | split(".")[0])), $version}]
      '';
      # Undeclared units of the last successful apply become _exist false units ahead of the rest
      document = pkgs.writeText "document.jq" ''
        def package($id; $exist): {
          type: "Microsoft.WinGet/Package", name: $id, dependsOn: ["winget"],
          properties: ({id: $id, source: "winget", acceptAgreements: true} + ((select($exist) | {useLatest: true}) // {_exist: false})),
        };
        def identity: .properties | [.keyPath, .valueName, .id];
        $packages[0] as $packages | $rows[0] as $rows | ($ledger[0] // {}) as $ledger
        | [$rows[] | select(.manager == "winget") | .id] as $winget
        | [$rows[] | select(.manager == "scoop") | .id | split("/") | {Name: .[1], Source: .[0]}] as $apps
        | $base[0]
        | .resources += [($packages.present[] | package(.; true)), ($packages.absent[] | package(.; false)), ($winget[] | package(.; true))]
        | .resources += [$apps | select(length > 0) | $packages.scoop.units[]]
        | .resources += [$rows[] | . as $row | $packages.tools[.manager] // empty
            | (.. | strings) |= (gsub("\\{id\\}"; $row.id) | gsub("\\{version\\}"; $row.version)) | .dependsOn += $winget]
        | .resources |= unique_by(.name)
        | [.resources[] | identity] as $current
        | [($ledger.resources // [])[] | select(.properties._exist != false and (identity | IN($current[]) | not))
            | {type, name: "absent: \(.name)", properties: ({_exist: false} + (.properties | with_entries(select(.key | IN("keyPath", "valueName", "id", "source")))))}] as $prune
        | (.resources[] | select(.name == "win11debloat") | .dependsOn) += [$prune[].name]
        | .resources = $prune + .resources
        | {configuration: ., scoopfile: {config: $packages.scoop.config, buckets: ($apps | map(.Source) | unique | map({Name: ., Source: "https://github.com/ScoopInstaller/\(.[:1] | ascii_upcase)\(.[1:])"})), apps: $apps}}
      '';
    in
    {
      home.packages = lib.optional (app != null) (
        pkgs.writeShellApplication {
          name = "windows-setup";
          meta.description = "Apply the Parallels VM and Windows guest configuration; --plan tests the guest without changing it";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.jq
            pkgs.local.tscli
            pkgs._1password-cli
            pkgs.curl
            pkgs.netcat
          ];
          text = ''
            declare -A entries=([apply]=setup [--plan]=plan)
            entry=''${entries[''${1:-apply}]:?usage: windows-setup [--plan]}
            vm=${lib.escapeShellArg vm.name}
            share=${share}
            prl() { ${lib.escapeShellArg prlctl} "$@"; }
            # prlctl exec reports guest codes above 255 and dropped Tools sessions alike as 255, so every call is bounded
            guest() { timeout 60 ${lib.escapeShellArg prlctl} exec "$vm" "$@"; }
            encode() { iconv -f UTF-8 -t UTF-16LE <<<"$1" | base64; }
            info() { prl list -i -j "$vm" | jq '.[0]'; }
            stage=$(mktemp -d)
            trap 'prl set "$vm" --shf-host-del "$share" >/dev/null 2>&1; rm -rf -- "$stage"' EXIT
            cp -R --no-preserve=mode ${payload}/. "$stage"
            jq -n ${lib.escapeShellArg (builtins.toJSON packages)} > "$stage/packages.json"

            # --- [TOOLCHAIN]

            # Project flakes name their Windows toolchain; each row's manager installs its newest release
            for dir in ${
              lib.escapeShellArgs (
                map (repo: "${config.local.host.devRoot}/${repo}") (lib.attrNames user.repositories)
              )
            }; do
              [[ -f $dir/flake.nix ]] || continue
              nix eval --json --impure --expr \
                "(builtins.getFlake \"git+file://$dir\").legacyPackages.${pkgs.stdenv.hostPlatform.system}.windows-toolchain or { }"
            done | jq -s 'add // {}' | jq --slurpfile packages "$stage/packages.json" -f ${rows} > "$stage/rows.json"

            # --- [HOST]

            halt() {
              case $(prl status "$vm") in
                *running) prl stop "$vm" ;;
                *suspended | *paused) prl resume "$vm" && prl stop "$vm" ;;
              esac
            }
            configure() { prl set "$vm" "$@" >/dev/null 2>&1 || { halt && prl set "$vm" "$@" >/dev/null; }; }
            snapshot() { prl snapshot-list "$vm" -j | jq -r --arg name "$share" 'to_entries[] | select(.value.name == $name) | .key'; }
            [[ $entry == plan ]] || {
              # Rollback point for the whole apply, removed once it succeeds
              [[ -n $(snapshot) ]] || prl snapshot "$vm" -n "$share" -d "Rollback point taken by $share" >/dev/null
              configure ${
                lib.cli.toCommandLineShell (option: {
                  option = "--${option}";
                  sep = null;
                  explicitBool = false;
                }) vm.settings
              }
              ! info | jq -e '.Hardware | has("cdrom0")' >/dev/null || configure --device-del cdrom0
              info | jq -e '.Hardware | has("hdd1")' >/dev/null ||
                configure --device-add hdd --type expand --size ${toString vm.devDrive.sizeMiB} --iface sata
              shopt -s nullglob
              declare -A shared=()
              for path in ${
                lib.concatMapStringsSep " " (glob: lib.replaceStrings [ " " ] [ "\\ " ] glob) vm.folders
              }; do
                [[ -d $path ]] && shared[''${path##*/}]=$path
              done
              hosted=$(info | jq '."Host Shared Folders" | del(.enabled)')
              for name in "''${!shared[@]}"; do
                case $(jq -r --arg name "$name" --arg path "''${shared[$name]}" \
                  '.[$name] | (select(. == null) | "add") // (select(.path == $path and .enabled and .mode == "rw") | "keep") // "set"' <<<"$hosted") in
                  add) prl set "$vm" --shf-host-add "$name" --path "''${shared[$name]}" --mode rw >/dev/null ;;
                  set) prl set "$vm" --shf-host-set "$name" --path "''${shared[$name]}" --mode rw --enable >/dev/null ;;
                esac
              done
              # Shares nothing declares go, so the guest sees exactly the declared folders
              for name in $(jq -r --arg share "$share" 'keys[] | select(. != $share)' <<<"$hosted"); do
                [[ -v shared[$name] ]] || prl set "$vm" --shf-host-del "$name" >/dev/null
              done
              printf '%s\n' "''${!shared[@]}" | jq -R '"\\\\Mac\\" + .' | jq -s --slurpfile setup "$stage/setup.json" \
                '. as $pins | $setup[0] | .pins = $pins' > "$stage/setup.json.new"
              mv "$stage/setup.json.new" "$stage/setup.json"
            }
            prl set "$vm" --shf-host-add "$share" --path "$stage" --mode ro >/dev/null
            case $(prl status "$vm") in
              *stopped) prl start "$vm" >/dev/null ;;
              *suspended | *paused) prl resume "$vm" >/dev/null ;;
            esac
            # Tools mid-update or a session not yet signed in drops exec, so each gate retries until all three pass
            ready() {
              [[ $(info | jq -r .GuestTools.state) == installed ]] &&
                guest cmd /c ver >/dev/null 2>&1 &&
                guest --current-user cmd /c ver >/dev/null 2>&1
            }
            await() {
              local deadline=$((SECONDS + 600))
              until ready; do
                ((SECONDS < deadline)) || exit 69
                sleep 5
              done
            }
            await

            # --- [GUEST]

            # Ledger of the last converged apply; type exits 1 when none exists, 255 when Tools dropped the call
            until guest cmd /d /c type '${state}\applied.json' >"$stage/applied.json" 2>/dev/null || (($? == 1)); do sleep 5; done
            jq -n --slurpfile packages "$stage/packages.json" --slurpfile rows "$stage/rows.json" \
              --slurpfile base "$stage/configuration.json" \
              --slurpfile ledger "$stage/applied.json" -f ${document} > "$stage/document.json"
            jq .configuration "$stage/document.json" > "$stage/configuration.winget"
            jq .scoopfile "$stage/document.json" > "$stage/scoopfile.json"
            # Elevated task in the signed-in session: no consent prompt, no stored password, no window, and it outlives any Tools drop
            guest powershell -NoProfile -EncodedCommand "$(encode "
              \$null = New-Item -ItemType Directory -Force '${state}'
              Remove-Item '${state}\exit' -ErrorAction Ignore
              schtasks /Create /F /TN $share /RU ${user.username} /IT /RL HIGHEST /SC ONCE /ST 00:00 /TR 'conhost.exe --headless \\\\Mac\\$share\\$entry.cmd' 2>&1 | Out-Null
              schtasks /Run /TN $share | Out-Null
              exit \$LASTEXITCODE
            ")" >/dev/null 2>&1
            deadline=$((SECONDS + 7200))
            until code=$(guest cmd /d /c type '${state}\exit' 2>/dev/null) && code=''${code//[[:space:]]/} && [[ -n $code ]]; do
              ((SECONDS < deadline)) || exit 69
              sleep 5
            done
            guest cmd /d /c type '${state}\setup.log' || :
            [[ $entry == setup ]] || exit $((code != 0))
            # 3010: a computer rename or sign-in policy waits for the restart
            [[ $code != 3010 ]] || { halt && prl start "$vm" >/dev/null && await && code=0; }
            # PowerToys starts at sign-in; a second launch would only open its settings window
            guest --current-user powershell -NoProfile -EncodedCommand "$(encode "\$null = @(Get-Process PowerToys -ErrorAction Ignore).Count -or (Start-Process ([Environment]::ExpandEnvironmentVariables('${powertoys.executable}')))")"

            # Atuin joins the Mac's synced history; credentials come from 1Password at apply time
            atuin="\$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User'); atuin"
            guest --current-user powershell -NoProfile -EncodedCommand "$(encode "$atuin status")" 2>/dev/null | grep -q Username ||
              guest --current-user powershell -NoProfile -EncodedCommand "$(encode "$atuin login -u '$(op read ${lib.escapeShellArg refs.ATUIN_USERNAME.ref})' -p '$(op read ${lib.escapeShellArg refs.ATUIN_PASSWORD.ref})' -k '$(op read ${lib.escapeShellArg refs.ATUIN_KEY.ref})'")"

            # --- [TAILNET]

            # Device provisioning: one browser consent makes a user-owned node, https://tailscale.com/docs/features/oauth-apps/device-provisioning
            tailscale='C:\Program Files\Tailscale\tailscale.exe'
            enroll() {
              local secret client state consent listener request query pair token redirect=http://127.0.0.1:${toString vm.consentPort}/callback
              local -A params
              secret=$(op read ${lib.escapeShellArg refs.TAILSCALE_DEVICE_PROVISIONING_SECRET.ref})
              client=''${secret#tskey-app-}
              client=''${client%%-*}
              state=$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')
              consent="https://login.tailscale.com/a/oauth_authorize?client_id=$client&redirect_uri=$redirect&scope=auth_keys:create:once&state=$state&response_type=code"
              # Listener binds before the browser opens and waits up to 15 minutes for the redirect
              printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nConnection: close\r\n\r\nTailscale consent received\n' |
                timeout 900 nc -N -l 127.0.0.1 ${toString vm.consentPort} >"$stage/callback" &
              listener=$!
              until lsof -nP -iTCP:${toString vm.consentPort} -sTCP:LISTEN >/dev/null; do sleep 0.2; done
              open "$consent"
              wait "$listener" || {
                printf 'windows-setup: no consent redirect on %s within 15 minutes (state %s); approve %s and rerun\n' "$redirect" "$state" "$consent" >&2
                exit 75
              }
              request=$(head -1 "$stage/callback")
              query=''${request#*\?}
              query=''${query%% *}
              for pair in ''${query//&/ }; do params[''${pair%%=*}]=''${pair#*=}; done
              [[ ''${params[state]-} == "$state" && -n ''${params[code]-} ]] || {
                printf 'windows-setup: consent redirect without a matching state and code: %s\n' "''${request%%code=*}" >&2
                exit 77
              }
              token=$(curl -fsS https://api.tailscale.com/api/v2/oauth/token \
                --data-urlencode grant_type=authorization_code --data-urlencode "code=''${params[code]}" \
                --data-urlencode "client_id=$client" --data-urlencode "client_secret=$secret" \
                --data-urlencode "redirect_uri=$redirect" | jq -jer .access_token)
              guest "$tailscale" up --reset --unattended --auth-key "$token" --hostname ${vm.hostname}
              tscli set device key --device "$(guest "$tailscale" status --json | jq -jer .Self.ID)" --disable-expiry >/dev/null
            }
            guest "$tailscale" status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null || enroll

            [[ $code == 0 ]] || {
              printf 'windows-setup: guest apply exited %s; snapshot %s kept for prlctl snapshot-switch %q -i %s\n' "$code" "$share" "$vm" "$(snapshot)" >&2
              exit 1
            }
            prl snapshot-delete "$vm" -i "$(snapshot)" >/dev/null
          '';
        }
      );
    };
}
