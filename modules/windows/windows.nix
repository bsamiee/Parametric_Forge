{
  config,
  renderKnownHosts,
  renderSshConfig,
  renderSshdConfig,
  sshClientBlocks,
  sshEnvironments,
  sshKnownHosts,
  sshLoginKeys,
  tailnetPolicy,
  ...
}:
let
  inherit (config.local.secrets) refs;
  inherit (config.local) manifest;
in
{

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
      app = config.local.applications.parallels;
      json = pkgs.formats.json { };
      powertoys = import ./_powertoys.nix { inherit lib; };
      prlctl = "${app.path}/Contents/MacOS/prlctl";
      # Parallels rows this host launches; each row names its VM, tailnet node, guest account and apply command
      guests = lib.filterAttrs (
        _: row: row.modality == "vm-parallels" && row.launchHost == config.local.host.name
      ) config.local.site.hosts;
      mkSetup =
        row:
        let
          # PowerShell 7.7 ships its release zip and an MSIX, no MSI; Scoop's install of the zip keeps a real pwsh.exe behind
          # the junction each update retargets, where the MSIX alias activates a package container per sshd logon
          pwsh = rec {
            app = "main/pwsh";
            name = baseNameOf app;
            dir = "${lib.replaceStrings [ "/" ] [ "\\" ] row.homeDir}\\scoop\\apps\\${name}\\current";
            exe = "${dir}\\pwsh.exe";
          };
          share = "${row.name}-setup";
          state = "C:\\ProgramData\\${share}";
          paths = lib.mapAttrs (_: file: "${state}\\${file}") {
            taskbar = "taskbar-layout.xml";
            start = "start-pins.json";
          };

          # --- [MACHINE]

          vm = {
            hostname = row.name;
            # prlctl set flags; a flag the running VM refuses applies after a stop
            settings = {
              cpus = row.cores;
              memsize = row.memory;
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
            # Row's data disk, formatted in the guest as a Dev Drive for package caches
            devDrive = {
              sizeMiB = row.disk;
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
              "Microsoft.PowerToys"
              "Microsoft.OpenSSH.Preview"
              "Tailscale.Tailscale"
              "Docker.DockerCLI"
              "Docker.Buildx"
              "Docker.DockerCompose"
              "OpenAI.Codex"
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
            # Each absent package goes once the units it names hold; the MSIX PowerShell yields to the Scoop build
            absent = {
              "Microsoft.OneDrive" = [ ];
              "Microsoft.Outlook" = [ ];
              "Microsoft.Teams" = [ ];
              "Microsoft.PowerShell" = [ pwsh.name ];
            };
            # Each toolchain row names its manager; WinGet lags Node majors and CMake releases, which Scoop buckets carry
            toolchain = {
              node.scoop = "versions/nodejs{major}";
              cmake.scoop = "main/cmake";
              resvg.scoop = "main/resvg";
              pnpm.winget = "pnpm.pnpm";
              uv.winget = "astral-sh.uv";
              llvm.winget = "LLVM.LLVM";
              cargo-nextest.winget = "nextest.cargo-nextest";
              dotnet = {
                winget = "Microsoft.DotNet.SDK.{major}";
                # WinGet carries no SDK of a major before its first preview
                prerelease.nightly = "dotnet-sdk";
              };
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
                  # The installer holds its own file past its exit, so the file stays for Storage Sense
                  nightly = {
                    test = "[bool]((dotnet --list-sdks) -match '^{version}\\s')";
                    set = "$setup = Join-Path $env:TEMP '{id}.exe'; Invoke-WebRequest \"https://ci.dot.net/public/Sdk/{version}/{id}-{version}-$([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier).exe\" -OutFile $setup; $run = Start-Process $setup -Wait -PassThru -ArgumentList '/install /quiet /norestart'; $null = $run.ExitCode -in 0, 3010 -or $(throw \"{id} {version} installer exited $($run.ExitCode)\")";
                  };
                  cargo = {
                    test = "[bool]((cargo install --list) -match '^{id} v{version}:')";
                    set = "cargo install {id} --version {version} --locked";
                  };
                };
            # Scoop's own pre-release channel; Scoop and its pwsh always join, the apps unit only when a row names Scoop
            # Installer and Scoop run as child console hosts, since both read console colors the DSC host lacks
            scoop =
              let
                # Windows PowerShell hosts Scoop for pwsh, which Scoop refuses to replace while a pwsh of its own runs it
                inbox = "powershell -NoProfile -ExecutionPolicy Bypass -File (Get-Command scoop.ps1).Source";
              in
              {
                config.scoop_branch = "develop";
                units = [
                  (unit "WindowsPowerShellScript" "scoop" [ "Git.Git" ]
                    "[bool](Get-Command scoop.cmd -ErrorAction Ignore)"
                    "powershell -NoProfile -ExecutionPolicy Bypass -File \\\\Mac\\${share}\\scoop-install.ps1 -RunAsAdmin; $null = $LASTEXITCODE -eq 0 -or $(throw \"Scoop installer exited $LASTEXITCODE\")"
                  )
                  (unit "WindowsPowerShellScript" pwsh.name [ "scoop" ]
                    "(Test-Path -LiteralPath '${pwsh.exe}') -and -not ((${inbox} status) -match '^${pwsh.name}\\s')"
                    "${inbox} @(if (Test-Path -LiteralPath '${pwsh.exe}') { 'update', '${pwsh.name}' } else { 'install', '${pwsh.app}' }); $null = $LASTEXITCODE -eq 0 -or $(throw \"Scoop exited $LASTEXITCODE\")"
                  )
                ];
                apps =
                  script "scoop-apps" [ "scoop" ]
                    "$want = (Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps.Name; -not $want.Where({ -not (Test-Path -LiteralPath \"$env:USERPROFILE\\scoop\\apps\\$_\\current\") }) -and [bool]((scoop.cmd status) -match 'Everything is ok')"
                    "scoop.cmd import '${scoopfile}'; scoop.cmd update @((Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps.Name)";
              };
          };
          msvc.components = [
            "Microsoft.VisualStudio.Workload.VCTools"
            "Microsoft.VisualStudio.Component.VC.Tools.ARM64"
          ];
          openSshClient = "OpenSSH.Client~~~~0.0.1.0";
          adminAcl = "/inheritance:r /grant:r Administrators:F SYSTEM:F";
          sshKeys = {
            host = {
              path = "%ProgramData%\\ssh\\ssh_host_ed25519_key";
              acl = adminAcl;
            };
            user = {
              path = "%USERPROFILE%\\.ssh\\${baseNameOf row.keys.identityFile}";
              acl = "/inheritance:r /grant:r ${row.user}:F";
            };
          };

          # --- [CONFIGURATION]

          registry = import ./_registry.nix {
            inherit
              lib
              config
              tailnetPolicy
              vm
              paths
              pwsh
              ;
          };
          guest = import ./_files.nix {
            inherit
              lib
              pkgs
              config
              renderKnownHosts
              renderSshConfig
              renderSshdConfig
              sshClientBlocks
              sshEnvironments
              sshKnownHosts
              sshLoginKeys
              row
              share
              paths
              pins
              ;
          };
          # Processes started before an install see its PATH entries only after a reread
          machinePath = "$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')";
          # PowerShellScript units run on the pwsh unit's build; WindowsPowerShellScript units run on the inbox host ahead of it
          unit = host: name: dependsOn: test: set: {
            type = "Microsoft.DSC.Transitional/${host}";
            inherit name dependsOn;
            properties = lib.mapAttrs (_: body: "${machinePath}; ${body}") {
              testScript = test;
              setScript = set;
            };
          };
          script = unit "PowerShellScript";
          scoopfile = "\\\\Mac\\${share}\\scoopfile.json";
          debloat = import ./_debloat.nix { inherit lib; };
          debloatStamp = "$os = Get-ItemProperty 'HKLM:\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion'; $stamp = '${builtins.hashString "sha256" "${manifest.pins.win11debloat.hash}${builtins.toJSON debloat}"} {0}.{1}' -f $os.CurrentBuildNumber, $os.UBR";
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
              # Win32-OpenSSH from WinGet replaces the inbox client; DISM's API refuses the packaged DSC and pwsh
              # (dism_dsc and the DISM cmdlets fail with REGDB_E_CLASSNOTREG), so the capability goes through Dism.exe
              (script "openssh-client" [ "Microsoft.OpenSSH.Preview" ]
                "[bool]((Dism.exe /Online /English /Get-CapabilityInfo /CapabilityName:${openSshClient}) -match '^State : Not Present')"
                "Dism.exe /Online /English /Quiet /NoRestart /Remove-Capability /CapabilityName:${openSshClient}"
              )
              # An SSH logon has no desktop. The vendor's logon task owns the interactive named pipe.
              (script "cua-driver" [ ]
                "[bool](Get-Command cua-driver.exe -ErrorAction Ignore) -and [bool](Get-ScheduledTask -TaskName cua-driver-serve -ErrorAction Ignore)"
                ''
                  $directory = New-Item -Force -ItemType Directory -Path (Join-Path $env:TEMP 'cua-driver')
                  'install.ps1', '_install-common.psm1' | ForEach-Object {
                    Invoke-WebRequest "https://raw.githubusercontent.com/trycua/cua/main/libs/cua-driver/scripts/$_" -OutFile (Join-Path $directory.FullName $_)
                  }
                  & '${pwsh.exe}' -NoProfile -File (Join-Path $directory.FullName 'install.ps1') -Channel nightly -AutoStart -NoConnect -NoTest
                  $null = $LASTEXITCODE -eq 0 -or $(throw "Cua Driver installer exited $LASTEXITCODE")
                ''
              )
              (script "experimental-features" [ ]
                "-not (Get-ExperimentalFeature | Where-Object Enabled -EQ $false)"
                "Get-ExperimentalFeature | Where-Object Enabled -EQ $false | Enable-ExperimentalFeature -Scope CurrentUser"
              )
              # Win11Debloat has no state query, so a stamp of its release, its config and the cumulative update it ran under stands in; an update that reseeds apps reruns it
              (script "win11debloat" [ ]
                "${debloatStamp}; (Get-Content -LiteralPath '${state}\\debloat' -ErrorAction Ignore) -eq $stamp"
                "$run = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \\\\Mac\\${share}\\Win11Debloat\\Win11Debloat.ps1 -Silent -Config \\\\Mac\\${share}\\debloat.json'; $null = $run.ExitCode -eq 0 -or $(throw \"Win11Debloat exited $($run.ExitCode)\"); ${debloatStamp}; Set-Content -LiteralPath '${state}\\debloat' -Value $stamp"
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
          # Guest step data; pins fill in from the shares at apply time
          setup = {
            inherit (vm) devDrive hostname;
            inherit state;
            files = lib.mapAttrs (target: _: builtins.hashString "sha256" target) files;
            theme = guest.theme.target;
            restartOnChange = {
              "%ProgramData%\\ssh\\sshd_config" = "sshd";
              "${sshKeys.host.path}.pub" = "sshd";
              "%ProgramData%\\Tailscale\\tailscaled-env.txt" = "Tailscale";
            };
            merge = powertoys.merge // {
              "%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json" =
                guest.terminal;
            };
            pins = [ ];
            acl."%ProgramData%\\ssh\\administrators_authorized_keys" = adminAcl;
            inherit (config.local.powershell) inits;
            # Tools whose program resolves take their global settings before the cleaners run
            configure = [
              # pnpm ranks its global config beneath each pnpm-workspace.yaml, which an npm_config_store_dir variable would outrank
              {
                program = "pnpm";
                args = [
                  "config"
                  "set"
                  "--location"
                  "global"
                  "store-dir"
                  "${vm.devDrive.letter}:\\packages\\pnpm-store"
                ];
              }
            ];
            # Each apply ends with the cleaners whose program resolves: superseded app versions, components, and caches
            clean = [
              {
                program = "scoop.cmd";
                args = [
                  "cleanup"
                  "--all"
                  "--cache"
                ];
              }
              {
                program = "uv";
                args = [
                  "cache"
                  "prune"
                ];
              }
              {
                program = "pnpm";
                args = [
                  "store"
                  "prune"
                ];
              }
              {
                program = "dotnet";
                args = [
                  "nuget"
                  "locals"
                  "http-cache"
                  "--clear"
                ];
              }
              {
                program = "atuin";
                args = [
                  "store"
                  "compact"
                ];
              }
              {
                program = "Dism.exe";
                args = [
                  "/Online"
                  "/Cleanup-Image"
                  "/StartComponentCleanup"
                  "/Quiet"
                ];
              }
            ];
            # Shortcuts installers drop leave both desktops
            desktops = [
              "shell:Desktop"
              "shell:Common Desktop"
            ];
            # Screenshots follow the shared Downloads
            knownFolders."{B7BEDE81-DF94-4682-A7D8-57A52620B86F}" = "shell:Downloads";
          };
          files =
            guest.files
            // (
              # The guest uses its launch host's SSH contexts, including its local linux-builder alias.
              config.home.file
              |> lib.filterAttrs (
                path: _: lib.hasPrefix "${config.programs.docker-cli.configDir}/contexts/meta/" path
              )
              |> lib.mapAttrs' (
                path: file:
                lib.nameValuePair (lib.replaceStrings
                  [ config.programs.docker-cli.configDir "/" ]
                  [ "%USERPROFILE%\\.docker" "\\" ]
                  path
                ) file.source
              )
            )
            // lib.mapAttrs' (
              kind: key:
              lib.nameValuePair "${key.path}.pub" (pkgs.writeText "${kind}.pub" "${row.keys.${kind}}\n")
            ) sshKeys;
          crlf = name: lines: pkgs.writeText name (lib.concatMapStrings (line: "${line}\r\n") lines);
          fonts = config.local.theme.fonts.package pkgs;
          payload = pkgs.runCommandLocal "${share}-payload" { nativeBuildInputs = [ pkgs.libarchive ]; } ''
            mkdir -p $out/files $out/fonts $out/Win11Debloat
            cp ${./setup.ps1} $out/setup.ps1
            cp ${json.generate "setup.json" setup} $out/setup.json
            cp ${json.generate "debloat.json" debloat} $out/debloat.json
            cp ${pkgs.fetchurl { inherit (manifest.pins.scoop-installer) url hash; }} $out/scoop-install.ps1
            cp ${guest.theme.source} $out/windows.theme
            ${lib.concatMapAttrsStringSep "\n" (
              target: source: "cp -L ${source} $out/files/${setup.files.${target}}"
            ) files}
            bsdtar -xf ${
              pkgs.fetchurl { inherit (manifest.pins.win11debloat) url hash; }
            } -C $out/Win11Debloat --strip-components 1
            # Task entry points; the exit file carries the full exit code prlctl exec truncates
            cp ${
              crlf "setup.cmd" [
                "@echo off"
                "set here=%~dp0"
                # Scoop's pwsh leads PATH, so DSC script units and setup.ps1 take it once the pwsh unit installs it, the next pwsh until then
                "set \"PATH=${pwsh.dir};%PATH%\""
                "> ${state}\\exit echo running"
                "call :apply %1 > ${state}\\setup.log 2>&1"
                "> ${state}\\exit echo %errorlevel%"
                "exit /b"
                ":apply"
                "winget configure %1 --file %here%configuration.winget --accept-configuration-agreements --disable-interactivity"
                "if not \"%1\"==\"\" exit /b %errorlevel%"
                "set configured=%errorlevel%"
                "taskkill /f ${lib.concatMapStringsSep " " (exe: "/im ${exe}") powertoys.processes} >nul 2>&1"
                "pwsh -NoProfile -ExecutionPolicy Bypass -File %here%setup.ps1 -Configured %configured%"
              ]
            } $out/setup.cmd
            cp ${crlf "plan.cmd" [ "@call %~dp0setup.cmd test" ]} $out/plan.cmd
            cp ${fonts}/share/fonts/truetype/* ${fonts}/share/windows/fonts.json $out/fonts/
          '';
          # Repositories declaring a Windows toolchain each evaluate it as a flake attribute, merged in repository order
          toolchain =
            user.repositories
            |> lib.filterAttrs (_: repository: repository.windowsToolchain)
            |> lib.mapAttrsToList (
              repo: _:
              "nix eval --json ${lib.escapeShellArg "git+file://${config.local.host.devRoot}/${repo}#legacyPackages.${pkgs.stdenv.hostPlatform.system}.windows-toolchain"}"
            )
            |> lib.concatMapStrings (command: "${command}; ");
          # Toolchain rows expand to one row per version, pre-release versions under their own manager where one is named; a row without a manager stops the apply
          rows = pkgs.writeText "rows.jq" ''
            ${builtins.toJSON packages.toolchain} as $managers
            | reduce inputs as $toolchain ({}; . + $toolchain)
            | [to_entries[] | .key as $row
              | ($managers[$row] // error("${share}: no manager for toolchain row \($row)")) as $choices
              | (.value | arrays[], strings) as $version
              | (($choices.prerelease | select(. != null and ($version | contains("-")))) // ($choices | del(.prerelease)) | to_entries[0]) as {key: $manager, value: $pattern}
              | {$manager, id: ($pattern | sub("\\{major\\}"; $version | split(".")[0])), $version}]
          '';
          # One read of the VM yields whether it holds cdrom0 and hdd1, then the share plan: declared shares are added or corrected
          # and shares nothing declares go, as NUL-delimited argc+argv records
          shares = pkgs.writeText "shares.jq" ''
            .[0] as $vm
            | ($vm.Hardware | has("cdrom0", "hdd1") | tostring),
              (($vm."Host Shared Folders" | del(.enabled)) as $hosted
                | ($ARGS.positional | INDEX(split("/")[-1])) as $declared
                | (($declared | to_entries[] | .key as $name | .value as $path | $hosted[$name] as $held
                    | (select($held == null) | ["--shf-host-add", $name, "--path", $path, "--mode", "rw"])
                      // (select($held | .path != $path or (.enabled | not) or .mode != "rw")
                        | ["--shf-host-set", $name, "--path", $path, "--mode", "rw", "--enable"])),
                  ($hosted | keys[] | select(. != $share and $declared[.] == null) | ["--shf-host-del", .]))
                | (length | tostring), .[])
          '';
          # Undeclared units of the last successful apply become _exist false units ahead of the rest
          document = pkgs.writeText "document.jq" ''
            def package($id; $exist): {
              type: "Microsoft.WinGet/Package", name: $id, dependsOn: ["winget"],
              properties: ({id: $id, source: "winget", acceptAgreements: true} + ((select($exist) | {useLatest: true}) // {_exist: false})),
            };
            def identity: .properties | [.keyPath, .valueName, .id];
            ${builtins.toJSON packages} as $packages | $rows[0] as $rows | ($ledger[0] // {}) as $ledger
            | [$rows[] | select(.manager == "winget") | .id] as $winget
            | [$rows[] | select(.manager == "scoop") | .id | split("/") | {Name: .[1], Source: .[0]}] as $apps
            | ${builtins.toJSON configuration}
            | .resources += [($packages.present[] | package(.; true)), ($packages.absent | to_entries[] | .value as $after | package(.key; false) | .dependsOn += $after), ($winget[] | package(.; true))]
            | .resources += $packages.scoop.units + [$apps | select(length > 0) | $packages.scoop.apps]
            | .resources += [$rows[] | . as $row | $packages.tools[.manager] // empty
                | (.. | strings) |= (gsub("\\{id\\}"; $row.id) | gsub("\\{version\\}"; $row.version)) | .dependsOn += $winget]
            | (.resources[] | select(.type == "Microsoft.DSC.Transitional/PowerShellScript") | .dependsOn) += ["${pwsh.name}"]
            | .resources |= unique_by(.name)
            | (.resources | INDEX(identity | tojson)) as $current
            | [($ledger.resources // [])[] | select(.properties._exist != false and ($current[identity | tojson] == null))
                | {type, name: "absent: \(.name)", properties: ({_exist: false} + (.properties | with_entries(select(.key | IN("keyPath", "valueName", "id", "source")))))}] as $prune
            | (.resources[] | select(.name == "win11debloat") | .dependsOn) += [$prune[].name]
            | .resources = $prune + .resources
            | {configuration: ., scoopfile: {config: $packages.scoop.config, buckets: ($apps | map(.Source) | unique | map({Name: ., Source: "https://github.com/ScoopInstaller/\(.[:1] | ascii_upcase)\(.[1:])"})), apps: $apps}}
            | (.configuration | tojson), (.scoopfile | tojson)
          '';
          separator = builtins.fromJSON ''"\u000c"'';
          # Sync server registers its owner account under the GitHub owner name
          atuinOwner = config.local.site.network.github.owner;
          credentials = pkgs.writeText "${share}-credentials.tpl" (
            lib.concatMapStrings (name: "{{ ${refs.${name}.ref} }}${separator}") (
              [
                "ATUIN_PASSWORD"
                "ATUIN_KEY"
              ]
              ++ map (kind: row.keys.items.${kind}) (lib.attrNames sshKeys)
            )
          );
          expandFolder =
            glob:
            if lib.hasSuffix "/*" glob then
              "${lib.escapeShellArg (lib.removeSuffix "*" glob)}*/"
            else
              "${lib.escapeShellArg glob}/";
          timeouts = {
            guest = 60;
            ready = 600;
            apply = 7200;
            tailscale = 900;
          };
        in
        pkgs.writeShellApplication {
          name = share;
          meta.description = "Apply the ${row.name} Parallels VM and guest configuration or run WinGet configuration test with --plan";
          runtimeInputs = [
            pkgs.coreutils
            pkgs.findutils
            pkgs.jq
            pkgs._1password-cli
          ];
          text = ''
            set -Eeuo pipefail
            shopt -s array_expand_once extglob inherit_errexit lastpipe nullglob varredir_close
            trap 'exit $((128 + BASH_TRAPSIG))' HUP INT TERM
            declare -A entries=([apply]=setup [--plan]=plan)
            entry=''${entries[''${1:-apply}]:?usage: ${share} [--plan]}
            vm=${lib.escapeShellArg row.name}
            share=${share}
            prl() { ${lib.escapeShellArg prlctl} "$@"; }
            # prlctl exec reports guest codes above 255 and dropped Tools sessions alike as 255, so every call is bounded
            guest() { timeout ${toString timeouts.guest} ${lib.escapeShellArg prlctl} exec "$vm" "$@"; }
            # Windows PowerShell serializes progress records to a redirected stderr as CLIXML
            encode() { iconv -f UTF-8 -t UTF-16LE <<<"\$ProgressPreference = 'SilentlyContinue'; $1" | base64 --wrap=0; }
            stage=''${ mktemp -d; }
            toolchain=""
            cleanup() {
              [[ -z $toolchain ]] || kill -- "-$toolchain" 2>/dev/null || :
              prl set "$vm" --shf-host-del "$share" >/dev/null 2>&1 || :
              rm -rf -- "$stage"
            }
            trap cleanup EXIT
            cp -R --no-preserve=mode ${payload}/. "$stage"

            # --- [TOOLCHAIN]

            # Each row's manager installs its newest release; the evaluation runs in its own process group while the VM is prepared and booted
            set -m
            ({ :; ${toolchain}} | jq -n -f ${rows} >"$stage/rows.json") &
            toolchain=$!
            set +m

            # --- [HOST]

            # Parallels' service runs while its app does
            prl list >/dev/null 2>&1 || {
              open -g ${lib.escapeShellArg app.path}
              deadline=$((SECONDS + ${toString timeouts.ready}))
              until prl list >/dev/null 2>&1; do
                ((SECONDS < deadline)) || exit 69
                sleep 2
              done
            }
            halt() {
              case ''${ prl status "$vm"; } in
                *running) prl stop "$vm" ;;
                *suspended | *paused) prl resume "$vm" && prl stop "$vm" ;;
              esac
            }
            configure() { prl set "$vm" "$@" >/dev/null 2>&1 || { halt && prl set "$vm" "$@" >/dev/null; }; }
            snapshots() { prl snapshot-list "$vm" -j | jq -r --arg name "$share" 'to_entries[] | select(.value.name == $name) | .key'; }
            [[ $entry == plan ]] || {
              # Rollback point for the whole apply, removed once it succeeds
              mapfile -t snaps < <(snapshots)
              wait "$!"
              (( ''${#snaps[@]} )) || prl snapshot "$vm" -n "$share" -d "Rollback point taken by $share" >/dev/null
              configure ${
                lib.cli.toCommandLineShell (option: {
                  option = "--${option}";
                  sep = null;
                  explicitBool = false;
                }) vm.settings
              }
              # Existing directories alone; trailing slash matches directories under nullglob
              folders=()
              for d in ${lib.concatMapStringsSep " " expandFolder vm.folders}; do
                [[ ! -d $d ]] || folders+=("''${d%/}")
              done
              mapfile -t -d "" plan < <(prl list -i -j "$vm" | jq --raw-output0 --arg share "$share" -f ${shares} --args "''${folders[@]}")
              wait "$!"
              [[ ''${plan[0]} != true ]] || configure --device-del cdrom0
              [[ ''${plan[1]} == true ]] ||
                configure --device-add hdd --type expand --size ${toString vm.devDrive.sizeMiB} --iface sata
              i=2
              while (( i < ''${#plan[@]} )); do
                n=''${plan[i]}
                prl set "$vm" "''${plan[@]:i+1:n}" >/dev/null
                i+=$((n + 1))
              done
              jq '.pins = [$ARGS.positional[] | "\\\\Mac\\" + split("/")[-1]]' "$stage/setup.json" --args "''${folders[@]}" > "$stage/setup.json.new"
              mv "$stage/setup.json.new" "$stage/setup.json"
            }
            prl set "$vm" --shf-host-add "$share" --path "$stage" --mode ro >/dev/null
            case ''${ prl status "$vm"; } in
              *stopped) prl start "$vm" >/dev/null ;;
              *suspended | *paused) prl resume "$vm" >/dev/null ;;
            esac
            # --- [GUEST]

            # Read the ledger through Tools and wait for the interactive desktop under the same deadline.
            # cmd returns 1 on the first run, when the ledger does not exist.
            deadline=$((SECONDS + ${toString timeouts.ready}))
            until guest --current-user cmd /c ver >/dev/null 2>&1 &&
              { guest cmd /d /c type '${state}\applied.json' >"$stage/applied.json" 2>/dev/null || (($? == 1)); }; do
              ((SECONDS < deadline)) || exit 69
              sleep 5
            done
            wait "$toolchain"
            toolchain=""
            mapfile -t -d "" documents < <(jq -n --raw-output0 --slurpfile rows "$stage/rows.json" --slurpfile ledger "$stage/applied.json" -f ${document})
            wait "$!"
            printf '%s\n' "''${documents[0]}" >"$stage/configuration.winget"
            printf '%s\n' "''${documents[1]}" >"$stage/scoopfile.json"

            # Only public keys cross the shared folder. Tools writes each private key as its owner before sshd starts.
            ps_quote() { printf "'%s'" "''${1//\'/\'\'}"; }
            [[ $entry == plan ]] || {
              mapfile -d $'\f' -t secrets < <(op inject --no-warning --in-file ${credentials})
              wait "$!"
              ${lib.concatImapStringsSep "\n" (
                index: kind:
                let
                  inherit (sshKeys.${kind}) path acl;
                in
                ''
                  guest ${
                    lib.optionalString (kind == "user") "--current-user "
                  }powershell -NoProfile -EncodedCommand "''${ encode "
                    \$ErrorActionPreference = 'Stop'
                    \$path = [Environment]::ExpandEnvironmentVariables('${path}')
                    \$directory = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName(\$path))
                    \$pending = Join-Path \$directory.FullName ([IO.Path]::GetRandomFileName())
                    try {
                      \$null = New-Item -ItemType File -Path \$pending
                      \$null = icacls.exe \$pending ${acl}
                      if (\$LASTEXITCODE) { exit \$LASTEXITCODE }
                      [IO.File]::WriteAllText(\$pending, ''${ ps_quote "''${secrets[${toString (index + 1)}]}"; } + [char]10)
                      Move-Item -LiteralPath \$pending -Destination \$path -Force
                    } finally { [IO.File]::Delete(\$pending) }
                  "; }"
                ''
              ) (lib.attrNames sshKeys)}
            }

            # Elevated task in the signed-in session: no consent prompt, no stored password, no window, and it outlives any Tools drop
            guest powershell -NoProfile -EncodedCommand "''${ encode "
              \$ErrorActionPreference = 'Stop'
              \$null = New-Item -ItemType Directory -Force '${state}'
              Remove-Item '${state}\exit' -ErrorAction Ignore
              Register-ScheduledTask -TaskName $share -Force -Action (New-ScheduledTaskAction -Execute conhost.exe -Argument '--headless \\\\Mac\\$share\\$entry.cmd') -Principal (New-ScheduledTaskPrincipal -UserId ${row.user} -LogonType Interactive -RunLevel Highest) | Start-ScheduledTask
            "; }" >/dev/null
            deadline=$((SECONDS + ${toString timeouts.apply}))
            exited() { code=$(guest cmd /d /c type '${state}\exit' 2>/dev/null) && code=''${code//[[:space:]]/} && [[ $code =~ ^-?[0-9]+$ ]]; }
            # A newly queued task can still read Ready. Only the running marker belongs to this invocation.
            ended() { [[ $code == running && $(guest schtasks /query /tn "$share" /fo csv /nh 2>/dev/null) == *'"Ready"'* ]] && ! exited; }
            until exited; do
              ((SECONDS < deadline)) || exit 69
              ! ended || {
                printf '%s: guest task ended without an exit code; rerun %s\n' "$share" "$share" >&2
                exit 1
              }
              sleep 5
            done
            guest cmd /d /c type '${state}\setup.log' || :
            [[ $entry == setup ]] || exit $((code != 0))
            # 3010: a computer rename or package install takes effect on the next restart without forcing a disruptive reboot
            [[ $code != 3010 ]] || {
              printf '%s: guest apply converged; restart %s to apply pending rename or updates\n' "$share" "$vm" >&2
              code=0
            }
            mapfile -t snaps < <(snapshots)
            wait "$!"
            [[ $code == 0 ]] || {
              printf '%s: guest apply exited %s; snapshot kept for prlctl snapshot-switch %q -i %s\n' "$share" "$code" "$vm" "''${snaps[0]-}" >&2
              exit 1
            }
            # PowerToys starts at sign-in; a second launch would only open its settings window
            guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "\$null = @(Get-Process PowerToys -ErrorAction Ignore).Count -or (Start-Process ([Environment]::ExpandEnvironmentVariables('${powertoys.executable}')))"; }"

            # Atuin joins the owner's synced history with the same credential bundle.
            # PowerShell expands these in the guest
            # shellcheck disable=SC2016
            guest_path=${lib.escapeShellArg machinePath}
            guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "$guest_path; exit [int]((atuin status 2>\$null) -cnotcontains 'Username: ${atuinOwner}')"; }" || {
              guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "$guest_path; \$env:ATUIN_PASSWORD = ''${ ps_quote "''${secrets[0]}"; }; \$env:ATUIN_ENCRYPTION_KEY = ''${ ps_quote "''${secrets[1]}"; }; atuin logout; atuin login --username ${atuinOwner}"; }"
            }
            unset secrets

            # --- [TAILNET]

            # Native login keeps the guest user-owned. Pulumi manages expiry on subsequent deployments.
            tailscale='C:\Program Files\Tailscale\tailscale.exe'
            guest "$tailscale" status --json 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null || {
              timeout ${toString timeouts.tailscale} ${lib.escapeShellArg prlctl} exec "$vm" "$tailscale" up --reset --json |
                jq --unbuffered -r '.AuthURL // empty' | xargs -r -L 1 open
            }

            for snap in "''${snaps[@]}"; do
              prl snapshot-delete "$vm" -i "$snap" >/dev/null
            done
          '';
        };
    in
    {
      home.packages = lib.mapAttrsToList (_: mkSetup) guests;
    };
}
