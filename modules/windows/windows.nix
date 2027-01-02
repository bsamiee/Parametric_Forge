{
  claudeSettings,
  cliLogin,
  codexSettings,
  config,
  googleCredentials,
  injectBundle,
  lib,
  managedSettings,
  renderKnownHosts,
  renderSshConfig,
  renderSshdConfig,
  self,
  site,
  sshKnownHosts,
  sshLoginKeys,
  t3,
  tailnetPolicy,
  tailscaledEnv,
  toolchainsFor,
  toolset,
  ...
}:
let
  inherit (config.local) manifest theme;
  localSite = { inherit (config.local) applications hosts network; };
  rhino = manifest.pins.rhino-sdk-dotnet;
  storePrefix = "${builtins.storeDir}/";
  launcher = share: "C:\\ProgramData\\${share}\\session.ps1";
  envSubkey = "SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment";
  environmentKey = "HKLM\\${envSubkey}";
  machinePath = "$env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')";
  adminAcl = [
    "/inheritance:r"
    "/grant:r"
    "Administrators:F"
    "SYSTEM:F"
  ];
  pins = [
    { link = "%APPDATA%\\Microsoft\\Windows\\Start Menu\\Programs\\File Explorer.lnk"; }
    { app = "Microsoft.WindowsTerminal_8wekyb3d8bbwe!App"; }
    { link = "%ALLUSERSPROFILE%\\Microsoft\\Windows\\Start Menu\\Programs\\Google Chrome.lnk"; }
    { app = "Agilebits.1Password_amwd9z03whsfe!Agilebits.OnePassword"; }
  ];
  powertoys = import ./_powertoys.nix { inherit lib; };
  debloat = import ./_debloat.nix { inherit lib; };
  windowsTools = lib.concatMap lib.toList (lib.catAttrs "windows" (lib.attrValues toolset.tools));
  npm = lib.partition (lib.hasPrefix "npm:") windowsTools;
  pypi = lib.partition (lib.hasPrefix "pypi:") npm.wrong;
  native = lib.partition (lib.hasInfix "/") pypi.wrong;
  pwsh = rec {
    app = toolset.tools.pwsh.windows;
    name = baseNameOf app;
    sub = "scoop\\apps\\${name}\\current";
    exe = "{home}\\${sub}\\pwsh.exe";
  };
  toolManager =
    id:
    {
      true.scoop = id;
      false.winget = id;
    }
    .${lib.boolToString (lib.hasInfix "/" id)};
  hmHost =
    lib.findFirst (peer: peer.homeManager && lib.elem "dev" peer.aspects && peer.class == "nixos")
      (lib.findFirst (
        peer: peer.homeManager && lib.elem "dev" peer.aspects
      ) (throw "No dev Home Manager host") (lib.attrValues config.local.hosts))
      (lib.attrValues config.local.hosts);
  sharedHmConfig =
    self."${hmHost.class}Configurations".${hmHost.name}.config.home-manager.users.${hmHost.user};
  baseRow = lib.findFirst (row: row.class == "windows") (throw "No Windows host declared") (
    lib.attrValues config.local.hosts
  );
  standaloneRow =
    system:
    baseRow
    // {
      inherit system;
      name = "{hostname}";
      homeDir = "{homePosix}";
      devRoot = "{homePosix}/${site.workspace.directory}";
      modality = null;
      launchHost = null;
      keys = baseRow.keys // {
        host = null;
        user = null;
      };
    };
  pruneJq = ''
    def identity: .properties | [.keyPath, .valueName, .id];
    (.resources | INDEX(identity | tojson)) as $current
    | [($ledger[0].resources // [])[] | select(.properties._exist != false and ($current[identity | tojson] == null))
        | {type, name: "absent: \(.name)", properties: ({_exist: false} + (.properties | with_entries(select(.key | IN("keyPath", "valueName", "id", "source")))))}] as $prune
    | (.resources[] | select(.name == "win11debloat") | .dependsOn) += [$prune[].name]
    | .resources = $prune + .resources
  '';
  stagePayload = ''
    stage_payload() {
      local payload=$1 rows_jq=$2 doc_jq=$3 dest=$4 guest_json=$5 ledger=$6 tmp=$7
      shift 7
      local -a toolchains=() pins=()
      while (( $# )) && [[ $1 != -- ]]; do toolchains+=("$1"); shift; done
      (( ! $# )) || { shift; pins=("$@"); }
      mkdir -p -- "$dest/folders"
      cp -R --no-preserve=mode "$payload/." "$dest"
      {
        local ref
        for ref in "''${toolchains[@]}"; do
          nix eval --json "$ref" | jq --arg ref "$ref" '. + {_ref: $ref}'
        done
      } >"$tmp/toolchains.json"
      jq -n -f "$rows_jq" <"$tmp/toolchains.json" >"$tmp/rows.json"
      local field
      for field in folders sources; do
        jq -r --arg field "$field" 'select(.[$field] != null) | "\(.["_ref"]).\($field)"' "$tmp/toolchains.json" |
          xargs -r nix build --no-link --print-out-paths |
          xargs -r -I {} find {} -maxdepth 1 -type l -printf '%f\t%l\n' |
          jq -Rn '[inputs | split("\t") | {(.[0]): .[1]}] | add // {}' >"$tmp/$field.json"
      done
      jq -s --raw-output0 --argjson guest "$guest_json" '
        def entry: ltrimstr(${builtins.toJSON storePrefix}) | split("/")[0];
        [.[][] | entry] | unique[] | select(IN(.; ($guest.folders // [])[]) | not) | ${builtins.toJSON storePrefix} + .
      ' "$tmp/folders.json" "$tmp/sources.json" |
        xargs -0 -r cp -RL --no-preserve=mode -t "$dest/folders"
      jq --argjson guest "$guest_json" --slurpfile folders "$tmp/folders.json" --slurpfile sources "$tmp/sources.json" '
        (.. | strings) |= (split("{drive}") | join($guest.drive // "{drive}"))
        | .folders.names = ([$folders[0][], $sources[0][] | ltrimstr(${builtins.toJSON storePrefix}) | split("/")[0]] | unique)
        | .pins = $ARGS.positional
      ' "$payload/setup.json" --args "''${pins[@]}" >"$dest/setup.json"
      mapfile -t -d "" documents < <(jq -n --raw-output0 --argjson guest "$guest_json" --slurpfile rows "$tmp/rows.json" --slurpfile folders "$tmp/folders.json" --slurpfile sources "$tmp/sources.json" --slurpfile ledger "$ledger" -f "$doc_jq")
      wait "$!"
      printf '%s\n' "''${documents[0]}" >"$dest/configuration.winget"
      printf '%s\n' "''${documents[1]}" >"$dest/scoopfile.json"
    }
  '';

  # --- [GUEST] --------------------------------------------------------------------------

  mkGuest =
    {
      pkgs,
      hmConfig,
      row,
      share,
      revision,
    }:
    let
      json = pkgs.formats.json { };
      user = config.local.users.${row.user};
      arch =
        {
          aarch64 = {
            scoop = "arm64";
            llvm = "main/llvm-arm64";
            msvc = "Microsoft.VisualStudio.Component.VC.Tools.ARM64";
          };
          x86_64 = {
            scoop = "64bit";
            llvm = "main/llvm";
            msvc = "Microsoft.VisualStudio.Component.VC.Tools.x86.x64";
          };
        }
        .${(lib.systems.elaborate row.system).parsed.cpu.name};
      state = "C:\\ProgramData\\${share}";
      paths = lib.mapAttrs (_: file: "${state}\\${file}") {
        taskbar = "taskbar-layout.xml";
        start = "start-pins.json";
      };
      packageRoot = "{drive}:\\packages";
      folders = "${packageRoot}\\folders";
      unit = host: name: dependsOn: test: set: {
        type = "Microsoft.DSC.Transitional/${host}";
        inherit name dependsOn;
        properties = lib.mapAttrs (_: body: "${machinePath}; ${body}") {
          testScript = test;
          setScript = set;
        };
      };
      script = unit "PowerShellScript";
      scoopfile = "{root}\\scoopfile.json";
      openSshClient = "OpenSSH.Client~~~~0.0.1.0";
      msvc.components = [
        "Microsoft.VisualStudio.Workload.VCTools"
        arch.msvc
      ];
      sshKeys = {
        host = {
          path = "%ProgramData%\\ssh\\ssh_host_ed25519_key";
          acl = adminAcl;
        };
        user = {
          path = "%USERPROFILE%\\.ssh\\${baseNameOf row.keys.identityFile}";
          acl = [
            "/inheritance:r"
            "/grant:r"
            "${row.user}:F"
          ];
        };
      };

      # --- [PACKAGES]

      packages = {
        present = native.wrong ++ [
          "Microsoft.PowerToys"
          "Microsoft.OpenSSH.Preview"
          "Tailscale.Tailscale"
          "voidtools.Everything"
          "Google.Chrome.EXE"
          "AgileBits.1Password"
        ];
        absent = {
          "Microsoft.OneDrive" = [ ];
          "Microsoft.Outlook" = [ ];
          "Microsoft.Teams" = [ ];
          "Microsoft.PowerShell" = [ pwsh.name ];
        };
        toolchain =
          lib.genAttrs [ "cmake" "pnpm" "resvg" "uv" ] (name: toolManager toolset.tools.${name}.windows)
          // {
            node.scoop = "versions/nodejs{major}";
            llvm.scoop = arch.llvm;
            dotnet = {
              winget = "Microsoft.DotNet.SDK.{major}";
              prerelease.nightly = "dotnet-sdk";
            };
            dotnet-aspnetcore.winget = "Microsoft.DotNet.AspNetCore.{major}";
            dotnet-desktop.winget = "Microsoft.DotNet.DesktopRuntime.{major}";
            clangsharp.dotnet = "ClangSharpPInvokeGenerator";
            svg_to_ico.cargo = "svg_to_ico";
          };
        tools =
          lib.mapAttrs (manager: body: script "${manager}/{id}" (body.dependsOn or [ ]) body.test body.set)
            {
              dotnet = {
                test = "[bool](Get-Command dotnet -ErrorAction Ignore) -and [bool]((dotnet tool list --global --format json | ConvertFrom-Json).data.Where({ $_.packageId -eq '{id}' -and $_.version -eq '{version}' }))";
                set = "dotnet tool update --global {id} --version {version} --allow-downgrade {sources}";
              };
              nightly = {
                test = "[bool](Get-Command dotnet -ErrorAction Ignore) -and [bool](@(dotnet --list-sdks).Where({ $_.StartsWith('{version} ') }))";
                set = "$setup = Join-Path $env:TEMP '{id}-{version}.exe'; try { Invoke-WebRequest \"https://ci.dot.net/public/Sdk/{version}/{id}-{version}-$([Runtime.InteropServices.RuntimeInformation]::RuntimeIdentifier).exe\" -OutFile $setup; $run = Start-Process $setup -Wait -PassThru -ArgumentList '/install /quiet /norestart'; $null = $run.ExitCode -in 0, 3010 -or $(throw \"{id} {version} installer exited $($run.ExitCode)\") } finally { Remove-Item -LiteralPath $setup -Force -ErrorAction Ignore }";
              };
              cargo = {
                dependsOn = [
                  "msvc"
                  toolset.tools.rust.windows
                ];
                test = "[bool](Get-Command cargo -ErrorAction Ignore) -and [bool](@(cargo install --list).Where({ $_.StartsWith('{id} v{version}:') }))";
                set = "cargo install {id} --version {version} --locked";
              };
            };
        scoop =
          let
            bypass = "$null = (Get-ExecutionPolicy) -in 'Bypass', 'Unrestricted' -or (Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass -Force)";
            inbox = "powershell -NoProfile -ExecutionPolicy Bypass -File (Get-Command scoop.ps1).Source";
          in
          {
            present = [ "main/sccache" ] ++ lib.remove pwsh.app native.right;
            units = [
              (unit "WindowsPowerShellScript" "scoop" [ toolset.tools.git.windows ]
                "[bool](Get-Command scoop.cmd -ErrorAction Ignore)"
                "powershell -NoProfile -ExecutionPolicy Bypass -File '{root}\\scoop-install.ps1' -RunAsAdmin; $null = $LASTEXITCODE -eq 0 -or $(throw \"Scoop installer exited $LASTEXITCODE\")"
              )
              (unit "WindowsPowerShellScript" pwsh.name [ "scoop" ]
                "${bypass}; (Test-Path -LiteralPath '${pwsh.exe}') -and ('${pwsh.name}' -notin @(& (Get-Command scoop.ps1).Source status).Name)"
                "${inbox} @(if (Test-Path -LiteralPath '${pwsh.exe}') { 'update', '${pwsh.name}' } else { 'install', '${pwsh.app}' }); $null = $LASTEXITCODE -eq 0 -or $(throw \"Scoop exited $LASTEXITCODE\")"
              )
            ];
            apps =
              script "scoop-apps" [ "scoop" ]
                ''
                  $apps = (Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps
                  $installed = (@(scoop list).Where({ $_.Name -in $apps.Name }) | Group-Object -AsHashTable -AsString Name) ?? @{}
                  $unpinned = $apps.Where({ -not $_.Version }).Name
                  -not $apps.Where({ -not $installed[$_.Name] -or ($_.Version -and $_.Version -ne $installed[$_.Name][0].Version) }) -and (-not $unpinned -or -not @(scoop status).Where({ $_.Name -in $unpinned }))
                ''
                ''
                  scoop import '${scoopfile}'
                  $unpinned = (Get-Content -Raw -LiteralPath '${scoopfile}' | ConvertFrom-Json).apps.Where({ -not $_.Version }).Name
                  @(scoop status).Where({ $_.Name -in $unpinned }).ForEach({ scoop update $_.Name })
                '';
          };
      };

      # --- [CONFIGURATION]

      registry = import ./_registry.nix {
        inherit
          lib
          environmentKey
          hmConfig
          packageRoot
          paths
          pwsh
          row
          t3
          tailnetPolicy
          user
          ;
        inherit (pkgs.local) sccache;
        toolchains = toolchainsFor pkgs;
      };
      guest = import ./_files.nix {
        inherit
          lib
          pkgs
          codexSettings
          hmConfig
          managedSettings
          renderKnownHosts
          renderSshConfig
          renderSshdConfig
          sshKnownHosts
          sshLoginKeys
          tailscaledEnv
          theme
          user
          row
          share
          paths
          pins
          ;
        site = localSite;
        session = launcher share;
      };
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
          (script "openssh-client" [ "Microsoft.OpenSSH.Preview" ]
            "[bool]((Dism.exe /Online /English /Get-CapabilityInfo /CapabilityName:${openSshClient}) -match '^State : Not Present')"
            "Dism.exe /Online /English /Quiet /NoRestart /Remove-Capability /CapabilityName:${openSshClient}"
          )
          (script "git-usr-bin" [ toolset.tools.git.windows ]
            ''
              $dir = "$env:ProgramFiles\Git\usr\bin"
              ([Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('${envSubkey}').GetValue('Path', "", 'DoNotExpandEnvironmentNames') -split ';') -contains $dir
            ''
            ''
              $dir = "$env:ProgramFiles\Git\usr\bin"
              $reg = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('${envSubkey}', $true)
              try {
                $entries = @($reg.GetValue('Path', "", 'DoNotExpandEnvironmentNames') -split ';').Where({ $_ })
                $reg.SetValue('Path', (($entries + $dir | Select-Object -Unique) -join ';'), 'ExpandString')
              } finally { $reg.Dispose() }
            ''
          )
          (unit "WindowsPowerShellScript" "rhino" [ ]
            "[version](Get-ItemPropertyValue 'HKLM:\\SOFTWARE\\McNeel\\Rhinoceros\\${lib.versions.major rhino.version}.0\\Install' Version -ErrorAction Ignore) -ge [version]'${rhino.version}'"
            ''
              $ProgressPreference = 'SilentlyContinue'
              $stage = [IO.Directory]::CreateDirectory((Join-Path $env:TEMP ([IO.Path]::GetRandomFileName())))
              try {
                $installer = Join-Path $stage.FullName '${baseNameOf rhino.url}'
                Invoke-WebRequest -UseBasicParsing '${rhino.url}' -OutFile $installer
                $run = Start-Process $installer -Wait -PassThru -ArgumentList '-quiet -norestart ENABLE_AUTOMATIC_UPDATES=0 SEND_STATISTICS=0'
                $null = $run.ExitCode -in 0,3010 -or $(throw "Rhino installer exited $($run.ExitCode)")
              } finally { $stage.Delete($true) }
            ''
          )
          (script "cua-driver" [ ]
            "[bool](Get-Command cua-driver.exe -ErrorAction Ignore) -and [bool](Get-ScheduledTask -TaskName cua-driver-serve -ErrorAction Ignore)"
            ''
              $directory = [IO.Directory]::CreateDirectory((Join-Path $env:TEMP ([IO.Path]::GetRandomFileName())))
              try {
                'install.ps1', '_install-common.psm1' | ForEach-Object {
                  Invoke-WebRequest "https://raw.githubusercontent.com/trycua/cua/main/libs/cua-driver/scripts/$_" -OutFile (Join-Path $directory.FullName $_)
                }
                & '${pwsh.exe}' -NoProfile -File (Join-Path $directory.FullName 'install.ps1') -Channel nightly -AutoStart -NoConnect -NoTest
                $null = $LASTEXITCODE -eq 0 -or $(throw "Cua Driver installer exited $LASTEXITCODE")
              } finally { $directory.Delete($true) }
            ''
          )
          (script "experimental-features" [ ]
            "-not (Get-ExperimentalFeature | Where-Object Enabled -EQ $false)"
            "Get-ExperimentalFeature | Where-Object Enabled -EQ $false | Enable-ExperimentalFeature -Scope CurrentUser"
          )
          (script "win11debloat" [ ]
            "${debloatStamp}; (Get-Content -LiteralPath '${state}\\debloat' -ErrorAction Ignore) -eq $stamp"
            "$run = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \"{root}\\Win11Debloat\\Win11Debloat.ps1\" -Silent -Config \"{root}\\debloat.json\"'; $null = $run.ExitCode -eq 0 -or $(throw \"Win11Debloat exited $($run.ExitCode)\"); ${debloatStamp}; Set-Content -LiteralPath '${state}\\debloat' -Value $stamp"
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
      files =
        guest.files
        // {
          ${launcher share} = ./session.ps1;
          "${state}\\google\\accounts.py" = ../cli/google/accounts.py;
          "${state}\\google\\gateway.py" = ../cli/google/gateway.py;
        }
        // lib.concatMapAttrs (
          kind: key:
          lib.optionalAttrs (row.keys.${kind} != null) {
            "${key.path}.pub" = pkgs.writeText "${kind}.pub" "${row.keys.${kind}}\n";
          }
        ) sshKeys;
      setup = {
        inherit state;
        hostname = row.name;
        devRoot = lib.replaceStrings [ "/" "{homePosix}" ] [ "\\" "{home}" ] row.devRoot;
        configurationRevision = revision;
        npm = map (lib.removePrefix "npm:") npm.right;
        pypi = map (lib.removePrefix "pypi:") pypi.right;
        google = toolset.tools.google.requirements;
        muxer = toolset.tools.mcp-muxer.git;
        folders = {
          path = folders;
          names = [ ];
        };
        files = lib.mapAttrs (target: _: builtins.hashString "sha256" target) files;
        theme = guest.theme.target;
        restartOnChange = {
          "%ProgramData%\\ssh\\sshd_config" = "sshd";
          "%ProgramData%\\Tailscale\\tailscaled-env.txt" = "Tailscale";
        }
        // lib.optionalAttrs (row.keys.host != null) { "${sshKeys.host.path}.pub" = "sshd"; };
        merge = powertoys.merge // {
          "%USERPROFILE%\\.claude\\settings.json" = claudeSettings row user;
          "%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json" =
            guest.terminal;
        };
        pins = [ ];
        acl."%ProgramData%\\ssh\\administrators_authorized_keys" = adminAcl;
        inherit (hmConfig.local.powershell) inits;
        clean = [
          {
            program = "scoop.cmd";
            args = [
              "cleanup"
              "--all"
            ];
          }
          {
            program = "atuin";
            args = [
              "store"
              "compact"
            ];
          }
        ];
        knownFolders."{B7BEDE81-DF94-4682-A7D8-57A52620B86F}" = "shell:Downloads";
      };
      rows = pkgs.writeText "rows.jq" ''
        ${builtins.toJSON packages.toolchain} as $managers
        | [inputs | (.exact | to_entries[]), (.channels[] | {key: ., value: null})]
        | group_by(.key)
        | [ .[] | unique_by(.value)
          | ((select(length == 1) | first) // error("Conflicting Windows versions for \(first.key)"))
          | .key as $row
          | ($managers[$row] // error("${share}: no manager for toolchain row \($row)")) as $choices
          | (.value | arrays[], strings, nulls) as $version
          | (($choices.prerelease | select(. != null and (($version // "") | contains("-")))) // ($choices | del(.prerelease)) | to_entries[0]) as {key: $manager, value: $pattern}
          | {$row, $manager, id: ($pattern | sub("\\{major\\}"; ($version // "") | split(".")[0])), $version}]
      '';
      document = pkgs.writeText "document.jq" ''
        def package($id; $settings): {
          type: "Microsoft.WinGet/Package", name: $id, dependsOn: ["winget"],
          properties: ({id: $id, source: "winget", acceptAgreements: true} + $settings),
        };
        def store: ltrimstr(${builtins.toJSON storePrefix}) | split("/");
        def placed: [${builtins.toJSON folders}] + store | join("\\");
        def scoopApp:
          .version as $version | .id | split("/")
          | {Name: .[1], Bucket: .[0], Version: $version, Source: (($version | select(.) | "<auto-generated>") // .[0]),
              Info: (["${arch.scoop}", ($version | select(.) | "Held package")] | join(", "))};
        ${builtins.toJSON packages} as $packages | $rows[0] as $rows
        | ([$sources[0][] | "--add-source \u0027\(placed)\u0027"] | unique | join(" ")) as $sources
        | [$rows[] | select(.manager == "winget")] as $winget
        | ((([($packages.scoop.present - [($rows[] | select(.row == "node")) | ${builtins.toJSON toolset.tools.node.windows}])[] | {id: ., version: null} | scoopApp] | INDEX(.Name))
            + ([$rows[] | select(.manager == "scoop") | scoopApp] | INDEX(.Name))) | [.[]]) as $apps
        | ${builtins.toJSON configuration}
        | .resources += [(($packages.present - [$winget[].id])[] | package(.; {useLatest: true})), ($packages.absent | to_entries[] | .value as $after | package(.key; {_exist: false}) | .dependsOn += $after), ($winget[] | package(.id; {version}))]
        | .resources += [$folders[0] | to_entries[] | {type: "Microsoft.Windows/Registry", name: "folder: \(.key)",
            properties: {keyPath: ${builtins.toJSON environmentKey}, valueName: .key, valueData: {String: (.value | placed)}}}]
        | .resources += $packages.scoop.units + [$apps | select(length > 0) | $packages.scoop.apps]
        | .resources += [$rows[] | . as $row | $packages.tools[.manager] // empty
            | (.. | strings) |= (split("{id}") | join($row.id) | split("{version}") | join($row.version) | split("{sources}") | join($sources))
            | .dependsOn += [$rows[] | select(.row == $row.manager) | ({winget: .id}[.manager] // "\(.manager)/\(.id)")]]
        | (.resources[] | .. | strings) |= (split("{drive}") | join($guest.drive // "{drive}") | split("{root}") | join($guest.root // "{root}") | split("{hostname}") | join($guest.hostname // "{hostname}") | split("{home}") | join($guest.home // "{home}"))
        | (.resources[] | select(.type == "Microsoft.DSC.Transitional/PowerShellScript") | .dependsOn) += ["${pwsh.name}"]
        | .resources |= unique_by(.name)
        | ${pruneJq}
        | {configuration: ., scoopfile: {buckets: ($apps | map(.Bucket) | unique | map({Name: ., Source: "https://github.com/ScoopInstaller/\(.[:1] | ascii_upcase)\(.[1:])"})), apps: $apps}}
        | (.configuration | tojson), (.scoopfile | tojson)
      '';
      referencesJq = pkgs.writeText "references.jq" ''
        .vault as $vault | .credentials | del(.OP_SERVICE_ACCOUNT_TOKEN, .GOOGLE_DRIVE_MCP_CLIENT) | to_entries[]
        | select((.value.session | type) != "string")
        | "\(.key)=op://\($vault)/\(.value.item // .key)/\(.value.field // "token")"
      '';
      applyScript = pkgs.writeText "apply.ps1" ''
        param([string] $Drive = "", [string] $Hostname = "", [switch] $NoCommit)

        $ErrorActionPreference = 'Stop'
        $ProgressPreference = 'SilentlyContinue'
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
        $rawSetup = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'setup.json'))
        $rawDoc = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'configuration.winget'))
        $resolvedDrive = [string]@($Drive, (Get-Volume -FileSystemLabel 'Dev' -ErrorAction Ignore | Where-Object DriveLetter | Select-Object -ExpandProperty DriveLetter -First 1), $env:SystemDrive.Substring(0, 1) | Where-Object { $_ })[0]
        $resolvedHost = [string]@($Hostname, $env:COMPUTERNAME | Where-Object { $_ })[0]
        $rendered = -not ($rawDoc.Contains('{root}') -or $rawDoc.Contains('{drive}') -or $rawDoc.Contains('{hostname}') -or $rawDoc.Contains('{home}') -or $rawDoc.Contains('{homePosix}'))
        $state = (ConvertFrom-Json $rawSetup).state
        $null = [IO.Directory]::CreateDirectory($state)
        $work = @((Join-Path $state 'stage'), $PSScriptRoot)[[int]$rendered]
        $loginPath = Join-Path $work 'login.json'
        $ephemeralLogin = $false
        try {
          @($true).Where({ -not $rendered }).ForEach({
            @(Get-Item -LiteralPath $work -ErrorAction Ignore).ForEach({ Remove-Item -LiteralPath $_.FullName -Recurse -Force })
            $null = [IO.Directory]::CreateDirectory($work)
            Get-ChildItem -LiteralPath $PSScriptRoot | Where-Object Name -ne 'folders' | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $work $_.Name) -Recurse -Force }
            $esc = { param([string] $v) $v.Replace('\', '\\').Replace('"', '\"') }
            $homePosix = $env:USERPROFILE.Replace('\', '/')
            $sub = { param([string] $t) $t.Replace('{drive}', $resolvedDrive).Replace('{root}', (& $esc $work)).Replace('{hostname}', $resolvedHost).Replace('{homePosix}', $homePosix).Replace('{home}', (& $esc $env:USERPROFILE)) }
            [IO.File]::WriteAllText((Join-Path $work 'setup.json'), (& $sub $rawSetup))
            $docPath = Join-Path $work 'configuration.winget'
            [IO.File]::WriteAllText($docPath, (& $sub $rawDoc))
            Get-ChildItem -LiteralPath (Join-Path $work 'files') -File | ForEach-Object {
              $text = [IO.File]::ReadAllText($_.FullName)
              @($text).Where({ $_.Contains('{home}') }).ForEach({ [IO.File]::WriteAllText($_.FullName, (& $sub $_)) })
            }
            @(Get-Item -LiteralPath (Join-Path $state 'applied.json') -ErrorAction Ignore).Where({ Get-Command jq.exe -ErrorAction Ignore }).ForEach({
              $pruned = & jq.exe -c --slurpfile ledger $_.FullName -f (Join-Path $work 'prune.jq') $docPath
              $null = $LASTEXITCODE -eq 0 -or $(throw "jq exited $LASTEXITCODE")
              [IO.File]::WriteAllText($docPath, ($pruned -join "`n"))
            })
          })
          $setup = [IO.File]::ReadAllText((Join-Path $work 'setup.json')) | ConvertFrom-Json
          $null = [IO.Directory]::CreateDirectory($setup.folders.path)
          @(Get-Item -LiteralPath (Join-Path $PSScriptRoot 'folders') -ErrorAction Ignore).ForEach({
            Get-ChildItem -LiteralPath $_.FullName -Directory | Where-Object { -not (Test-Path -LiteralPath (Join-Path $setup.folders.path $_.Name)) } | ForEach-Object {
              $dest = Join-Path $setup.folders.path $_.Name
              & robocopy.exe $_.FullName "$dest.pending" /mir /mt /r:3 /w:5 /np /nfl /ndl /njh /njs
              $null = $LASTEXITCODE -lt 8 -or $(throw "robocopy exited $LASTEXITCODE")
              Move-Item -LiteralPath "$dest.pending" -Destination $dest -Force
            }
          })
          & winget.exe configure --file (Join-Path $work 'configuration.winget') --accept-configuration-agreements --disable-interactivity
          $null = $LASTEXITCODE -eq 0 -or $(throw "WinGet exited $LASTEXITCODE")
          $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User') + ";$env:USERPROFILE\${pwsh.sub}"
          @($true).Where({ -not (Test-Path -LiteralPath $loginPath) }).ForEach({
            $ephemeralLogin = $true
            @(Get-Item -LiteralPath (Join-Path $state 'session.ps1') -ErrorAction Ignore).ForEach({ & $_.FullName })
            $refsPath = Join-Path $work 'references.env'
            $refs = & jq.exe -r -f (Join-Path $work 'references.jq') (Join-Path $work 'toolset.json')
            $null = $LASTEXITCODE -eq 0 -or $(throw "jq exited $LASTEXITCODE")
            [IO.File]::WriteAllText($refsPath, (($refs -join "`n") + "`n"))
            $renderedLogin = & op.exe run --no-masking --env-file $refsPath -- jq.exe -f (Join-Path $work 'login.jq') (Join-Path $work 'toolset.json')
            $null = $LASTEXITCODE -eq 0 -or $(throw "op run exited $LASTEXITCODE")
            [IO.File]::WriteAllText($loginPath, ($renderedLogin -join "`n"))
          })
          @(${
            lib.concatMapStringsSep ", " (exe: "'${exe}'") powertoys.processes
          }) | ForEach-Object { Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($_)) -ErrorAction SilentlyContinue | Stop-Process -Force }
          & pwsh.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $work 'setup.ps1')
          $code = $LASTEXITCODE
          $null = $code -in 0, 3010 -or $(exit $code)
          @($true).Where({ -not $NoCommit }).ForEach({ Move-Item -LiteralPath (Join-Path $state 'applied.json.pending') -Destination (Join-Path $state 'applied.json') -Force })
          exit $code
        } finally {
          @($true).Where({ -not $rendered }).ForEach({ Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction Ignore })
          @($true).Where({ $rendered -and $ephemeralLogin }).ForEach({ Remove-Item -LiteralPath $loginPath -Force -ErrorAction Ignore })
        }
      '';
      crlf = name: lines: pkgs.writeText name (lib.concatMapStrings (line: "${line}\r\n") lines);
      fonts = theme.fonts.package pkgs;
      payload =
        pkgs.runCommandLocal "${share}-payload"
          {
            nativeBuildInputs = [
              pkgs.jq
              pkgs.libarchive
            ];
          }
          ''
            mkdir -p $out/files $out/fonts $out/Win11Debloat
            cp ${applyScript} $out/apply.ps1
            cp ${./setup.ps1} $out/setup.ps1
            cp ${../cli/google/signin.py} $out/signin.py
            cp ${../dev/agents.py} $out/agents.py
            cp ${../hosts/site.toml} $out/site.toml
            cp ${../cli/toolset.json} $out/toolset.json
            cp ${referencesJq} $out/references.jq
            cp ${pkgs.writeText "prune.jq" pruneJq} $out/prune.jq
            {
              cat ${../cli/login.jq}
              printf '\n| .environment += ({OP_SERVICE_ACCOUNT_TOKEN: env.OP_SERVICE_ACCOUNT_TOKEN} | with_entries(select(.value != null and .value != "")))\n'
            } > $out/login.jq
            cp ${json.generate "setup.json" setup} $out/setup.json
            cp ${json.generate "debloat.json" debloat} $out/debloat.json
            mapfile -t -d "" documents < <(jq -n --raw-output0 --argjson guest '{}' --argjson rows '[[]]' --argjson folders '[{}]' --argjson sources '[{}]' --argjson ledger '[{}]' -f ${document})
            printf '%s\n' "''${documents[0]}" > $out/configuration.winget
            printf '%s\n' "''${documents[1]}" > $out/scoopfile.json
            cp ${pkgs.fetchurl { inherit (manifest.pins.scoop-installer) url hash; }} $out/scoop-install.ps1
            cp ${guest.theme.source} $out/windows.theme
            ${lib.concatMapAttrsStringSep "\n" (
              target: source: "cp -L ${source} $out/files/${setup.files.${target}}"
            ) files}
            bsdtar -xf ${
              pkgs.fetchurl { inherit (manifest.pins.win11debloat) url hash; }
            } -C $out/Win11Debloat --strip-components 1
            cp ${
              crlf "setup.cmd" [
                "@echo off"
                "call :run %* > ${state}\\setup.log 2>&1"
                "> ${state}\\exit echo %errorlevel%"
                "exit /b %errorlevel%"
                ":run"
                "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"%~dp0apply.ps1\" -Drive %1 -NoCommit"
              ]
            } $out/setup.cmd
            cp ${fonts}/share/fonts/truetype/* ${fonts}/share/windows/fonts.json $out/fonts/
          '';
    in
    {
      inherit
        document
        folders
        payload
        rows
        sshKeys
        state
        ;
    };
in
{

  # --- [OUTPUTS] ------------------------------------------------------------------------

  perSystem =
    { pkgs, ... }:
    let
      standalone = lib.genAttrs [ "x86_64" "aarch64" ] (
        arch:
        mkGuest {
          inherit pkgs;
          hmConfig = sharedHmConfig;
          row = standaloneRow "${arch}-windows";
          share = "windows-setup";
          revision = self.lib.revision;
        }
      );
    in
    {
      legacyPackages.windows = lib.mapAttrs (_: guest: guest.payload) standalone;
      local.apps.windows-payload = pkgs.writeShellApplication {
        name = "windows-payload";
        meta = {
          description = "Stage a standalone Windows guest provisioning payload for x86_64 or aarch64";
          hydraPlatforms = [ ];
        };
        runtimeInputs = [
          pkgs.coreutils
          pkgs.findutils
          pkgs.jq
        ];
        text = ''
          set -Eeuo pipefail
          shopt -s array_expand_once inherit_errexit nullglob
          (( $# >= 2 )) || { printf 'usage: windows-payload {x86_64|aarch64} destination [toolchain ...]\n' >&2; exit 2; }
          arch=$1 dest=$2
          shift 2
          case $arch in
            x86_64) payload=${standalone.x86_64.payload} rows_jq=${standalone.x86_64.rows} doc_jq=${standalone.x86_64.document} ;;
            aarch64) payload=${standalone.aarch64.payload} rows_jq=${standalone.aarch64.rows} doc_jq=${standalone.aarch64.document} ;;
            *) printf 'windows-payload: unsupported architecture: %s\n' "$arch" >&2; exit 2 ;;
          esac
          ${stagePayload}
          rm -rf -- "$dest"
          tmp=$(mktemp -d)
          trap 'rm -rf -- "$tmp"' EXIT
          stage_payload "$payload" "$rows_jq" "$doc_jq" "$dest" '{}' /dev/null "$tmp" "$@"
        '';
      };
    };

  flake.modules.homeManager.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) host;
      guests = lib.filterAttrs (
        _: row:
        row.modality == "vm-parallels" && (row.launchHost == host.name || lib.elem "agent-host" host.roles)
      ) config.local.site.hosts;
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
            major = lib.versions.major rhino.version;
            session = launcher "${row.name}-setup";
          };
          text = builtins.readFile ./session.sh;
        }
      ) guests;
    };

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      osConfig,
      pkgs,
      ...
    }:
    let
      inherit (config.local) user;
      app = config.local.applications.parallels;
      prlctl = "${app.path}/Contents/MacOS/prlctl";
      guests = lib.filterAttrs (
        _: row: row.modality == "vm-parallels" && row.launchHost == config.local.host.name
      ) config.local.site.hosts;
      mkSetup =
        row:
        let
          share = "${row.name}-setup";
          workspace = row // {
            devRoot = "//Mac/${baseNameOf config.local.host.devRoot}";
          };
          guest = mkGuest {
            inherit pkgs share;
            hmConfig = config;
            row = workspace;
            revision = osConfig.system.configurationRevision;
          };
          inherit (guest) folders sshKeys state;

          # --- [MACHINE]

          vm = {
            settings = {
              cpus = row.guest.cores;
              memsize = row.guest.memory;
              auto-compress = "on";
              battery-status = "off";
              auto-switch-fullscreen = "off";
              startup-view = "headless";
              on-window-close = "keep-running";
              fullscreen-optimize-for-games = "on";
              high-resolution = "on";
              high-resolution-in-guest = "on";
              native-scaling-in-guest = "on";
              "3d-accelerate" = "highest";
              vertical-sync = "on";
              videosize = "auto";
              faster-vm = "on";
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
            devDrive = {
              sizeMiB = row.guest.disk;
              label = "Dev";
            };
            folders = [
              config.local.host.devRoot
              config.xdg.userDirs.documents
              "${config.home.homeDirectory}/Library/CloudStorage/*"
              "${config.home.homeDirectory}/MEGA"
            ];
          };
          toolchains =
            user.repositories
            |> lib.filterAttrs (_: repository: repository.windowsToolchain)
            |> lib.mapAttrsToList (
              repo: _:
              "git+file://${config.local.host.devRoot}/${repo}#legacyPackages.${pkgs.stdenv.hostPlatform.system}.windows-toolchain"
            );
          shares = pkgs.writeText "shares.jq" ''
            .[0] as $vm
            | ($vm.Hardware | has("cdrom0", "hdd1") | tostring),
              (($vm."Host Shared Folders" | del(.enabled)) as $hosted
                | ($ARGS.positional | INDEX(split("/")[-1])) as $declared
                | ($declared | to_entries[] | .key as $name | .value as $path | $hosted[$name] as $held
                    | (select($held == null) | ["--shf-host-add", $name, "--path", $path, "--mode", "rw"])
                      // (select($held | .path != $path or (.enabled | not) or .mode != "rw")
                        | ["--shf-host-set", $name, "--path", $path, "--mode", "rw", "--enable"]))
                | @sh)
          '';
          atuinOwner = config.local.site.network.github.owner;
          session = lib.attrNames (
            lib.filterAttrs (_: spec: (spec.session or true) == true) toolset.credentials
          );
          credentials = pkgs.writeText "${share}-credentials.tpl" (
            injectBundle (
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
              "${lib.escapeShellArg "${dirOf glob}/"}@(${lib.escapeShellArg (baseNameOf glob)})/";
          timeouts = {
            guest = 60;
            ready = 600;
            apply = 7200;
            tailscale = 900;
          };
        in
        pkgs.writeShellApplication {
          name = share;
          meta.description = "Apply the ${row.name} Parallels VM and guest configuration";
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
            (( ! $# )) || { printf 'usage: %s\n' ${share} >&2; exit 2; }
            vm=${lib.escapeShellArg row.name}
            share=${share}
            prl() { ${lib.escapeShellArg prlctl} "$@"; }
            guest() { timeout ${toString timeouts.guest} ${lib.escapeShellArg prlctl} exec "$vm" "$@"; }
            encode() { iconv -f UTF-8 -t UTF-16LE <<<"\$ProgressPreference = 'SilentlyContinue'; $1" | base64 --wrap=0; }
            defer() { trap "set +e; $1"$'\n'"''${ trap -P EXIT; }" EXIT; }
            stage=''${ mktemp -d; }
            work=''${ mktemp -d; }
            defer "rm -rf -- ''${stage@Q} ''${work@Q}"
            ${stagePayload}

            # --- [HOST]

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
            configure ${
              lib.cli.toCommandLineShell (option: {
                option = "--${option}";
                sep = null;
                explicitBool = false;
              }) vm.settings
            }
            folders=(${lib.concatMapStringsSep " " expandFolder vm.folders})
            folders=("''${folders[@]%/}")
            mapfile -t -d "" plan < <(prl list -i -j "$vm" | jq --raw-output0 -f ${shares} --args "''${folders[@]}")
            wait "$!"
            [[ ''${plan[0]} != true ]] || configure --device-del cdrom0
            [[ ''${plan[1]} == true ]] ||
              configure --device-add hdd --type expand --size ${toString vm.devDrive.sizeMiB} --iface sata
            (( ''${#plan[@]} == 2 )) || eval "''${| printf -v REPLY "prl set \"\$vm\" %s >/dev/null\n" "''${plan[@]:2}"; }"
            prl set "$vm" --shf-host-add "$share" --path "$stage" --mode ro >/dev/null
            defer "prl set ''${vm@Q} --shf-host-del ''${share@Q} >/dev/null"
            case ''${ prl status "$vm"; } in
              *stopped) prl start "$vm" >/dev/null ;;
              *suspended | *paused) prl resume "$vm" >/dev/null ;;
            esac

            # --- [GUEST]

            deadline=$((SECONDS + ${toString timeouts.ready}))
            until guest --current-user cmd /c ver >/dev/null 2>&1 &&
              { guest cmd /d /c type '${state}\applied.json' >"$work/applied.json" 2>/dev/null || (($? == 1)); }; do
              ((SECONDS < deadline)) || exit 69
              sleep 5
            done
            held=''${ guest powershell -NoProfile -EncodedCommand "''${ encode "
              \$ErrorActionPreference = 'Stop'
              \$volume = Get-Volume -FileSystemLabel '${vm.devDrive.label}' -ErrorAction Ignore | Where-Object DriveLetter | Select-Object -First 1
              if (-not \$volume) {
                \$disk = @(Get-Disk | Where-Object { -not \$_.IsBoot -and \$_.PartitionStyle -eq 'RAW' -and \$_.Size -eq ${toString vm.devDrive.sizeMiB}MB })
                if (\$disk.Count -ne 1) { throw 'Expected one uninitialized ${toString vm.devDrive.sizeMiB} MiB disk for ${vm.devDrive.label}' }
                \$volume = \$disk | Initialize-Disk -PartitionStyle GPT -PassThru | New-Partition -UseMaximumSize -AssignDriveLetter | Format-Volume -DevDrive -NewFileSystemLabel '${vm.devDrive.label}' -Confirm:\$false
              }
              if (-not \$volume) { throw \"Disk \$(\$disk.Number) has no volume with a drive letter for the Dev Drive\" }
              if (\$volume.FileSystem -eq 'ReFS') { \$null = fsutil.exe devdrv trust \"\$(\$volume.DriveLetter):\" }
              Set-MpPreference -PerformanceModeStatus Enabled
              \$folders = [IO.Directory]::CreateDirectory(\"${
                lib.replaceStrings [ "{drive}" ] [ "\\$(\\$volume.DriveLetter)" ] folders
              }\")
              ConvertTo-Json -Compress @{ drive = [string] \$volume.DriveLetter; folders = @(\$folders.GetDirectories() | ForEach-Object Name) }
            "; }"; }
            guest_ctx=$(jq -c --arg root "\\\\Mac\\$share" --arg hostname "$vm" --arg home ${
              lib.escapeShellArg (lib.replaceStrings [ "/" ] [ "\\" ] row.homeDir)
            } '. + {$root, $hostname, $home}' <<<"$held")
            pins=()
            for dir in "''${folders[@]}"; do pins+=("\\\\Mac\\''${dir##*/}"); done
            stage_payload ${guest.payload} ${guest.rows} ${guest.document} "$stage" "$guest_ctx" "$work/applied.json" "$work" ${lib.escapeShellArgs toolchains} -- "''${pins[@]}"

            ps_quote() { printf "'%s'" "''${1//\'/\'\'}"; }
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
                    \$null = icacls.exe \$pending ${
                      lib.concatMapStringsSep " " (arg: "'${lib.replaceStrings [ "'" ] [ "''" ] arg}'") acl
                    }
                    if (\$LASTEXITCODE) { exit \$LASTEXITCODE }
                    [IO.File]::WriteAllText(\$pending, ''${ ps_quote "''${secrets[${toString (index + 1)}]}"; } + [char]10)
                    Move-Item -LiteralPath \$pending -Destination \$path -Force
                  } finally { [IO.File]::Delete(\$pending) }
                "; }"
              ''
            ) (lib.attrNames sshKeys)}

            op_token=${lib.escapeShellArg config.programs.onepassword-secrets.tokenFile}
            op_value=""
            [[ ! -r $op_token ]] || op_value=$(<"$op_token")
            jq ${
              cliLogin config.programs.onepassword-secrets.secretPaths (
                googleCredentials
                ++ [
                  "GOOGLE_WORKSPACE_GAM_CLIENT_SECRETS"
                  "AGENT_INSTRUCTIONS"
                ]
                ++ session
              )
            } | jq --arg op "$op_value" '.environment += ({OP_SERVICE_ACCOUNT_TOKEN: ($op | rtrimstr("\n"))} | with_entries(select(.value != "")))' >"$stage/login.json"

            defer "guest powershell -NoProfile -EncodedCommand ''${ encode "
              \$ErrorActionPreference = 'Stop'
              Get-ScheduledTask -TaskName '$share' -ErrorAction SilentlyContinue | ForEach-Object {
                \$_ | Where-Object State -in Running,Queued | Stop-ScheduledTask
                \$_ | Unregister-ScheduledTask -Confirm:\$false
              }
              Remove-Item -LiteralPath '${state}\exit' -ErrorAction SilentlyContinue
            "; } >/dev/null"
            previous=$(guest powershell -NoProfile -EncodedCommand "''${ encode "
              \$ErrorActionPreference = 'Stop'
              \$null = New-Item -ItemType Directory -Force '${state}'
              Remove-Item -LiteralPath '${state}\exit' -ErrorAction SilentlyContinue
              \$task = Register-ScheduledTask -TaskName '$share' -Force -Action (New-ScheduledTaskAction -Execute conhost.exe -Argument '--headless \\\\Mac\\$share\\setup.cmd ''${ jq -r .drive <<<"$held"; }') -Principal (New-ScheduledTaskPrincipal -UserId ${row.user} -LogonType Interactive -RunLevel Highest) -Settings (New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Seconds ${toString timeouts.apply}))
              (\$task | Get-ScheduledTaskInfo).LastRunTime.Ticks
              \$task | Start-ScheduledTask
            "; }")
            previous=''${previous//[[:space:]]/}
            [[ $previous =~ ^[0-9]+$ ]]
            completion=''${ encode "
              \$ErrorActionPreference = 'Stop'
              \$run = Get-ScheduledTaskInfo -TaskName '$share' -TaskPath '\'
              \$ended = \$run.LastRunTime.Ticks -ne $previous -and (Get-ScheduledTask -TaskName '$share' -TaskPath '\').State -in 'Ready','Disabled'
              @(([string](Get-Content -Raw -LiteralPath '${state}\exit' -ErrorAction Ignore)).Trim(), (@(\$null, \"task:\$(\$run.LastTaskResult)\")[[int]\$ended]) | Where-Object { \$_ })[0]
            "; }
            deadline=$((SECONDS + ${toString timeouts.apply}))
            code=
            until [[ -n $code ]]; do
              ((SECONDS < deadline)) || exit 69
              code=$(guest powershell -NoProfile -EncodedCommand "$completion") || code=
              code=''${code//[[:space:]]/}
              [[ -n $code ]] || sleep 5
            done
            guest cmd /d /c type '${state}\setup.log' || :
            case $code in
              0) ;;
              3010) printf '%s: guest apply converged; restart %s to apply pending rename or updates\n' "$share" "$vm" >&2 ;;
              task:*)
                printf '%s: guest task ended without an exit code (Task Scheduler result %s)\n' "$share" "''${code#task:}" >&2
                exit 1 ;;
              *) printf '%s: guest apply exited %s\n' "$share" "$code" >&2; exit 1 ;;
            esac
            guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "\$null = @(Get-Process PowerToys -ErrorAction Ignore).Count -or (Start-Process ([Environment]::ExpandEnvironmentVariables('${powertoys.executable}')))"; }"

            guest_path=$(<${pkgs.writeText "machine-path.ps1" machinePath})
            atuin_signed_in=$(guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "$guest_path
              \$env:LC_ALL = 'en-US'
              \$out = @(atuin status 2>&1)
              \$ok = \$LASTEXITCODE -eq 0 -and [bool](\$out -ceq 'Username: ${atuinOwner}')
              \$loggedOut = \$LASTEXITCODE -ne 0 -and [bool](\$out -match 'You are not logged in to a sync server - cannot show sync status')
              \$null = \$ok -or \$loggedOut -or \$(throw (\$out -join [Environment]::NewLine))
              ConvertTo-Json \$ok -Compress
            "; }")
            case ''${atuin_signed_in%$'\r'} in
              true) ;;
              false)
                guest --current-user powershell -NoProfile -EncodedCommand "''${ encode "$guest_path; \$env:ATUIN_PASSWORD = ''${ ps_quote "''${secrets[0]}"; }; \$env:ATUIN_ENCRYPTION_KEY = ''${ ps_quote "''${secrets[1]}"; }; atuin logout; atuin login --username ${atuinOwner}; exit \$LASTEXITCODE"; }" ;;
              *) printf '%s: Atuin status did not identify the account\n' "$share" >&2; exit 1 ;;
            esac
            unset secrets

            # --- [TAILNET]

            tailscale='C:\Program Files\Tailscale\tailscale.exe'
            guest "$tailscale" status --json --peers=false 2>/dev/null | jq -e '.BackendState == "Running"' >/dev/null || {
              timeout ${toString timeouts.tailscale} ${lib.escapeShellArg prlctl} exec "$vm" "$tailscale" up --reset --json |
                jq --unbuffered -r '.AuthURL // empty' | xargs -r -L 1 open
            }
            guest cmd /d /c move /y '${state}\applied.json.pending' '${state}\applied.json'
          '';
        };
    in
    {
      home.packages = lib.mapAttrsToList (_: mkSetup) guests;
    };
}
