{

  # --- [CATALOG] ------------------------------------------------------------------------

  # Cask runs Parallels' installer, which owns the service and CLI links
  local.applications.parallels = {
    id = "com.parallels.desktop.console";
    path = "/Applications/Parallels Desktop.app";
    cask = "parallels";
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.local) theme user;
      app = config.local.applications.parallels or null;
      json = pkgs.formats.json { };
      home = "C:\\Users\\${user.username}";

      # --- [HOST]

      server = [
        "--cep"
        "off"
        "--verbose-log"
        "off"
        "--allow-attach-screenshots"
        "off"
        "--hide-license-request-params"
        "on"
        "--external-dev-auto-connect"
        "host"
      ];
      vm = rec {
        name = "Windows 11";
        hostname = lib.toLower (lib.head (lib.splitString " " name));
        # Loopback redirect URI registered on the tailscale-device-provisioning Tailscale OAuth app
        consentPort = 47615;
        # prlctl set flags; CPU and memory change only while the VM is stopped
        settings = {
          cpus = 8;
          memsize = 16384;
          auto-compress = "on";
          battery-status = "off";
          auto-switch-fullscreen = "off";
          startup-view = "fullscreen";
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
      share = "windows-setup";

      # --- [GUEST_PACKAGES]

      # WinGet ids; {major} expands per version of a list-valued toolchain row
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
        ];
        absent = [
          "Microsoft.OneDrive"
          "Microsoft.Outlook"
          "Microsoft.Teams"
        ];
        toolchain = {
          node = "OpenJS.NodeJS";
          pnpm = "pnpm.pnpm";
          uv = "astral-sh.uv";
          cmake = "Kitware.CMake";
          llvm = "LLVM.LLVM";
          cargo-nextest = "nextest.cargo-nextest";
          dotnet = "Microsoft.DotNet.SDK.{major}";
        };
      };
      # Visual Studio Build Tools components the toolchain links against
      msvc.components = [
        "Microsoft.VisualStudio.Workload.VCTools"
        "Microsoft.VisualStudio.Component.VC.Tools.ARM64"
      ];
      # Win11Debloat app ids and tweaks: https://github.com/Raphire/Win11Debloat
      debloat = {
        Version = "1.0";
        Apps = [
          "Clipchamp.Clipchamp"
          "Microsoft.BingNews"
          "Microsoft.BingSearch"
          "Microsoft.BingWeather"
          "Microsoft.MicrosoftOfficeHub"
          "Microsoft.MicrosoftSolitaireCollection"
          "Microsoft.MicrosoftStickyNotes"
          "Microsoft.OutlookForWindows"
          "Microsoft.StartExperiencesApp"
          "Microsoft.Todos"
          "Microsoft.Windows.DevHome"
          "Microsoft.WindowsAlarms"
          "Microsoft.WindowsCamera"
          "Microsoft.WindowsFeedbackHub"
          "Microsoft.WindowsSoundRecorder"
          "Microsoft.XboxGamingOverlay"
          "Microsoft.YourPhone"
          "MicrosoftCorporationII.QuickAssist"
          "MicrosoftWindows.Client.WebExperience"
          "MicrosoftWindows.CrossDevice"
          "MSTeams"
          # Consumer Copilot (Microsoft Store id)
          "XP9CXNGPPJ97XX"
        ];
        Tweaks =
          map
            (Name: {
              inherit Name;
              Value = true;
            })
            [
              "DisableTelemetry"
              "DisableSuggestions"
              "DisableLockscreenTips"
              "DisableEdgeAds"
              "DisableEdgeAI"
              "DisableNotepadAI"
              "DisablePaintAI"
              "DisableCopilot"
              "DisableRecall"
              "DisableAISvcAutoStart"
              "DisableBing"
              "DisableStoreSearchSuggestions"
              "DisableWidgets"
              "DisableStartRecommended"
              "DisableStartPhoneLink"
              "DisableSettings365Ads"
              "DisableSettingsHome"
              "DisableDVR"
              "DisableGameBarIntegration"
              "DisableFastStartup"
              "DisableStartupDelay"
              "EnableEndTask"
              "EnableLastActiveClick"
              "HideTaskview"
              "ShowSearchIconTb"
              "ExplorerToThisPC"
              "ShowKnownFileExt"
              "ShowHiddenFolders"
              "HideDesktopSpotlightIcon"
              "HideGallery"
              "HideOnedrive"
            ];
        Deployment = [
          {
            Name = "AppRemovalScopeIndex";
            Value = 0;
          }
          {
            Name = "SkipRegistryBackup";
            Value = true;
          }
        ];
      };

      # --- [GUEST_REGISTRY]

      # Values Win11Debloat leaves alone; Group Policy keys where Pro honors them
      registry = {
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\DataCollection" = {
          LimitDiagnosticLogCollection = 1;
          LimitDumpCollection = 1;
        };
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Windows Search".EnableDynamicContentInWSB = 0;
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\OneDrive".DisableFileSyncNGSC = 1;
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\StorageSense" = {
          AllowStorageSenseGlobal = 1;
          ConfigStorageSenseGlobalCadence = 7;
        };
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge" = {
          StartupBoostEnabled = 0;
          BackgroundModeEnabled = 0;
        };
        # Controlled feature rollouts arrive as soon as Windows Update offers them
        "HKLM\\SOFTWARE\\Microsoft\\WindowsUpdate\\UX\\Settings".IsContinuousInnovationOptedIn = 1;
        # Sleep after (AC) never
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Power\\PowerSettings\\29F6C1DB-86DA-48C5-9FDB-F2B67B1F44DA".ACSettingIndex =
          0;
        "HKLM\\SYSTEM\\CurrentControlSet\\Control\\Power".HibernateEnabled = 0;
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\PowerShell" = {
          EnableScripts = 1;
          ExecutionPolicy = "Bypass";
        };
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\PowerShellCore" = {
          EnableScripts = 1;
          ExecutionPolicy = "Bypass";
        };
        "HKLM\\SYSTEM\\CurrentControlSet\\Control\\Session Manager\\Environment" =
          lib.filterAttrs (name: _: lib.hasInfix "TELEMETRY" name) config.home.sessionVariables
          |> lib.mapAttrs (_: toString)
          |> lib.mergeAttrs (
            {
              POWERSHELL_TELEMETRY_OPTOUT = "1";
            }
            // lib.mapAttrs (_: dir: "${vm.devDrive.letter}:\\packages\\${dir}") {
              NUGET_PACKAGES = "nuget";
              npm_config_cache = "npm";
              npm_config_store_dir = "pnpm-store";
              UV_CACHE_DIR = "uv";
              PIP_CACHE_DIR = "pip";
            }
          );
        "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System" = {
          EnableLUA = 1;
          ConsentPromptBehaviorAdmin = 0;
          PromptOnSecureDesktop = 0;
          # Pins classic Admin Approval Mode; Administrator protection (2) would end silent elevation
          TypeOfAdminApprovalMode = 1;
        };
        "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\AppModelUnlock".AllowDevelopmentWithoutDevLicense =
          1;
        "HKLM\\SYSTEM\\CurrentControlSet\\Control\\FileSystem".LongPathsEnabled = 1;
        # Inline sudo
        "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo".Enabled = 3;
        "HKLM\\SOFTWARE\\OpenSSH".DefaultShell =
          "${home}\\AppData\\Local\\Microsoft\\WindowsApps\\pwsh.exe";
        # Tailscale system policies: https://tailscale.com/kb/1315/mdm-keys
        "HKLM\\SOFTWARE\\Policies\\Tailscale" = {
          UnattendedMode = "always";
          OnboardingFlow = "hide";
          InstallUpdates = "always";
          Hostname = vm.hostname;
        };
        "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\CabinetState".FullPath = 1;
        # Empty desktop: no Recycle Bin icon
        "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\HideDesktopIcons\\NewStartPanel"."{645FF040-5081-101B-9F08-00AA002F954E}" =
          1;
        # Chrome replaces Edge; owner signs in once and Chrome Sync carries the Mac profile
        "HKLM\\SOFTWARE\\Policies\\Google\\Chrome" = {
          BrowserSignin = 2;
          PromotionsEnabled = 0;
          PrivacySandboxPromptEnabled = 0;
        };
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\System".DefaultAssociationsConfiguration =
          "%ProgramData%\\windows-setup\\default-associations.xml";
        # Taskbar pins replace the defaults (Edge, Store) at each sign-in
        "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Explorer" = {
          StartLayoutFile = "%ProgramData%\\windows-setup\\taskbar-layout.xml";
          LockedStartLayout = 1;
        };
        # Grayscale smoothing for GDI and DirectWrite suits the resampled Retina frame
        "HKCU\\Control Panel\\Desktop".FontSmoothingType = 1;
        "HKCU\\Software\\Microsoft\\Avalon.Graphics\\DISPLAY1".ClearTypeLevel = 0;
        # Owner-chosen 150% on the Parallels display: three steps below the 300% Windows recommends
        "HKCU\\Control Panel\\Desktop\\PerMonitorSettings\\PRL50005001_06_07DD_49^4C08F40EDCE20CB330769518BE462964".DpiValue =
          4294967291;
        # Smallest standard pointer, the Accessibility pane's backing values
        "HKCU\\Control Panel\\Cursors".CursorBaseSize = 32;
        "HKCU\\Software\\Microsoft\\Accessibility".CursorSize = 1;
      }
      # 24-hour clock follows the Mac's AppleICUForce24HourTime
      //
        lib.optionalAttrs (config.targets.darwin.defaults.NSGlobalDomain.AppleICUForce24HourTime or false)
          {
            "HKCU\\Control Panel\\International" = {
              sShortTime = "HH:mm";
              sTimeFormat = "HH:mm:ss";
              iTime = "1";
            };
          };

      # --- [GUEST_CONFIGURATION]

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
            };
          }
          {
            type = "Microsoft.WinGet/AdminSettings";
            name = "winget-admin";
            properties.settings.InstallerHashOverride = true;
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
          {
            type = "Microsoft.DSC.Transitional/PowerShellScript";
            name = "experimental-features";
            dependsOn = [ "Microsoft.PowerShell" ];
            properties = {
              testScript = "-not (Get-ExperimentalFeature | Where-Object Enabled -EQ $false)";
              setScript = "Get-ExperimentalFeature | Where-Object Enabled -EQ $false | Enable-ExperimentalFeature -Scope CurrentUser";
            };
          }
          {
            type = "Microsoft.DSC.Transitional/PowerShellScript";
            name = "win11debloat";
            properties = {
              # Win11Debloat is idempotent and has no state query, so every apply reruns it
              testScript = "$false";
              # Own console window, since the script clears the screen
              setScript = "$run = Start-Process powershell.exe -Wait -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File \\\\Mac\\${share}\\Win11Debloat\\Win11Debloat.ps1 -Silent -Config \\\\Mac\\${share}\\debloat.json'; $null = $run.ExitCode -eq 0 -or $(throw \"Win11Debloat exited $($run.ExitCode)\")";
            };
          }
          {
            type = "Microsoft.DSC.Transitional/PowerShellScript";
            name = "msvc";
            dependsOn = [ "winget" ];
            properties = {
              testScript = ''
                $vswhere = "''${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
                (Test-Path -LiteralPath $vswhere) -and [bool](& $vswhere -products * -requires ${lib.last msvc.components} -property instanceId)
              '';
              setScript = "winget install --id Microsoft.VisualStudio.BuildTools --exact --silent --accept-package-agreements --accept-source-agreements --override '--quiet --wait --norestart ${
                lib.concatMapStringsSep " " (c: "--add ${c}") msvc.components
              } --includeRecommended'";
            };
          }
        ]
        ++ lib.concatLists (
          lib.mapAttrsToList (
            key: values:
            lib.mapAttrsToList (valueName: value: {
              type = "Microsoft.Windows/Registry";
              name = "${lib.last (lib.splitString "\\" key)}/${valueName}";
              properties = {
                keyPath = key;
                inherit valueName;
                valueData = if builtins.isInt value then { DWord = value; } else { String = value; };
              };
            }) values
          ) registry
        );
      };

      # --- [GUEST_FILES]

      terminal = {
        defaultProfile = "{574e775e-4f2a-5b96-ac1e-a2962a402336}";
        profiles.defaults = {
          elevate = false;
          colorScheme = theme.name;
          font = {
            face = lib.concatStringsSep ", " theme.fonts.chains.portable;
            inherit (theme.fonts.surfaces.terminal) size;
            cellHeight = toString theme.fonts.surfaces.terminal.lineHeight;
          };
        };
      };
      scheme.schemes = [
        (
          {
            inherit (theme) name;
          }
          // theme.hexOf {
            background = theme.roles.surface.base;
            foreground = theme.roles.text.primary;
            cursorColor = theme.roles.focus.active;
            selectionBackground = theme.roles.surface.selected;
          }
          // lib.listToAttrs (
            let
              slots = [
                "black"
                "red"
                "green"
                "yellow"
                "blue"
                "purple"
                "cyan"
                "white"
              ];
            in
            lib.zipListsWith (slot: color: lib.nameValuePair slot color.hex) (
              slots ++ map (slot: "bright${lib.strings.toSentenceCase slot}") slots
            ) (theme.ansi.normal ++ theme.ansi.bright)
          )
        )
      ];
      # Windows derives the accent palette only from an applied .theme, which it parses with CRLF lines alone
      windowsTheme =
        let
          mode = lib.strings.toSentenceCase theme.polarity;
        in
        lib.generators.toINI { } {
          Theme.DisplayName = lib.strings.toSentenceCase theme.name;
          # Wallpaper style keys make the section valid; Spotlight keeps the stock background
          "Control Panel\\Desktop" = {
            TileWallpaper = 0;
            WallpaperStyle = 10;
            WindowsSpotlight = 1;
          };
          VisualStyles = {
            Path = "%ResourceDir%\\Themes\\Aero\\Aero.msstyles";
            ColorStyle = "NormalColor";
            Size = "NormalSize";
            AutoColorization = 0;
            ColorizationColor = "0XC4${theme.roles.accent.primary.bare}";
            SystemMode = mode;
            AppMode = mode;
          };
          MasterThemeSelector.MTSM = "RJSPBS";
        }
        |> lib.replaceStrings [ "\n" ] [ "\r\n" ];
      fonts = theme.fonts.package pkgs;
      # Host paths, macOS helpers, and agent-only signing stay on the Mac
      gitconfig =
        let
          hostPath =
            s:
            builtins.isString s && (lib.hasPrefix "/" s || lib.hasInfix "/nix/store/" s || s == "osxkeychain");
          portable = value: lib.isAttrs value || !lib.any hostPath (lib.toList value);
          prune = lib.filterAttrs (_: value: value != { });
        in
        lib.recursiveUpdate
          (
            removeAttrs config.programs.git.iniContent [ "alias" ]
            |> lib.filterAttrsRecursive (_: portable)
            |> lib.mapAttrs (_: prune)
            |> prune
          )
          {
            commit.gpgSign = false;
            tag.gpgSign = false;
            core = {
              autocrlf = false;
              longpaths = true;
              symlinks = true;
            };
          };
      sshClient = removeAttrs config.programs.ssh.settings."*".data [ "ControlPath" ];
      sshd = ''
        PasswordAuthentication no
        Subsystem sftp sftp-server.exe
        Match Group administrators
          AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
      '';
      setup = {
        inherit (vm) devDrive;
        capabilitiesAbsent = [ "OpenSSH.Client~~~~0.0.1.0" ];
        files = {
          "%ProgramData%\\ssh\\sshd_config" = "sshd_config";
          "%ProgramData%\\Tailscale\\tailscaled-env.txt" = "tailscaled-env.txt";
          "%ProgramData%\\ssh\\administrators_authorized_keys" = "authorized_keys";
          "%ProgramData%\\windows-setup\\default-associations.xml" = "default-associations.xml";
          "%ProgramData%\\windows-setup\\taskbar-layout.xml" = "taskbar-layout.xml";
          "%USERPROFILE%\\.config\\starship.toml" = "starship.toml";
          "%USERPROFILE%\\.gitconfig" = "gitconfig";
          "%USERPROFILE%\\.ssh\\config" = "ssh_config";
          "%DOCUMENTS%\\PowerShell\\profile.ps1" = "profile.ps1";
          "%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\Fragments\\windows-setup\\theme.json" =
            "terminal-theme.json";
        };
        # Content-named file, so a palette change is a new CurrentTheme
        theme = "%LOCALAPPDATA%\\Microsoft\\Windows\\Themes\\windows-setup\\${theme.name}-${
          builtins.substring 0 8 (builtins.hashString "sha256" windowsTheme)
        }.theme";
        restartOnChange = {
          "%ProgramData%\\ssh\\sshd_config" = "sshd";
          "%ProgramData%\\Tailscale\\tailscaled-env.txt" = "Tailscale";
        };
        merge."%LOCALAPPDATA%\\Packages\\Microsoft.WindowsTerminal_8wekyb3d8bbwe\\LocalState\\settings.json" =
          "terminal.json";
        pins = [ ];
      };
      payload = pkgs.runCommandLocal "windows-setup-payload" { nativeBuildInputs = [ pkgs.unzip ]; } ''
        mkdir -p $out/fonts
        cp ${./windows.ps1} $out/windows.ps1
        cp ${json.generate "configuration.json" configuration} $out/configuration.json
        cp ${json.generate "setup.json" setup} $out/setup.json
        cp ${json.generate "debloat.json" debloat} $out/debloat.json
        cp ${pkgs.writeText "default-associations.xml" ''
          <?xml version="1.0" encoding="UTF-8"?>
          <DefaultAssociations>
          ${
            lib.concatMapStrings
              (id: ''
                <Association Identifier="${id}" ProgId="ChromeHTML" ApplicationName="Google Chrome" />
              '')
              [
                ".htm"
                ".html"
                "http"
                "https"
              ]
          }</DefaultAssociations>
        ''} $out/default-associations.xml
        cp ${pkgs.writeText "taskbar-layout.xml" ''
          <?xml version="1.0" encoding="utf-8"?>
          <LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">
            <CustomTaskbarLayoutCollection PinListPlacement="Replace">
              <defaultlayout:TaskbarLayout>
                <taskbar:TaskbarPinList>
                  <taskbar:DesktopApp DesktopApplicationID="Microsoft.Windows.Explorer" />
                  <taskbar:UWA AppUserModelID="Microsoft.WindowsTerminal_8wekyb3d8bbwe!App" />
                  <taskbar:DesktopApp DesktopApplicationID="Chrome" />
                </taskbar:TaskbarPinList>
              </defaultlayout:TaskbarLayout>
            </CustomTaskbarLayoutCollection>
          </LayoutModificationTemplate>
        ''} $out/taskbar-layout.xml
        unzip -q ${
          pkgs.fetchurl {
            url = "https://github.com/Raphire/Win11Debloat/releases/download/2026.12.09/Win11Debloat.zip";
            # SHA256SUMS of the release
            sha256 = "6bf14f2dbb1a243ced370064f99a7f5505a5b31f05c7e9903611e475d0e2ed45";
          }
        } -d release || (($? == 1)) # Release zip uses backslash separators, which unzip converts with a warning
        mv release/*/ $out/Win11Debloat
        cp ${json.generate "terminal.json" terminal} $out/terminal.json
        cp ${json.generate "terminal-theme.json" scheme} $out/terminal-theme.json
        cp ${pkgs.writeText "windows.theme" windowsTheme} $out/windows.theme
        cp ${
          (pkgs.formats.toml { }).generate "starship.toml" config.programs.starship.settings
        } $out/starship.toml
        cp ${pkgs.writeText "gitconfig" (lib.generators.toGitINI gitconfig)} $out/gitconfig
        cp ${pkgs.writeText "sshd_config" sshd} $out/sshd_config
        # Tailscale logging off, as on the Mac
        printf '%s\r\n' TS_NO_LOGS_NO_SUPPORT=true > $out/tailscaled-env.txt
        printf '%s\n' ${lib.escapeShellArg user.sshPublicKey} > $out/authorized_keys
        printf '%s\n' ${
          lib.escapeShellArgs (
            [ sshClient.header ]
            ++ lib.mapAttrsToList (
              key: value: "  ${key} ${if builtins.isBool value then lib.boolToYesNo value else toString value}"
            ) (removeAttrs sshClient [ "header" ])
          )
        } > $out/ssh_config
        printf '%s\r\n' '@echo off' \
          'winget configure --file "%~dp0configuration.winget" --accept-configuration-agreements --disable-interactivity' \
          'set configured=%errorlevel%' \
          'pwsh -NoProfile -ExecutionPolicy Bypass -File "%~dp0windows.ps1" || exit /b 1' \
          'exit /b %configured%' > $out/setup.cmd
        # Cached init absent until the first apply; the profile then starts without a prompt module
        printf '%s\n' 'Get-Item -LiteralPath "$env:LOCALAPPDATA\starship\init.ps1" -ErrorAction Ignore | ForEach-Object { . $_.FullName }' > $out/profile.ps1
        cp ${pkgs.writeText "launch.ps1" ''
          $log = Join-Path $env:TEMP 'windows-setup.log'
          $run = Start-Process cmd -Verb RunAs -PassThru -WindowStyle Hidden -ArgumentList "/c $PSScriptRoot\setup.cmd > $log 2>&1"
          # Cached handle keeps ExitCode readable for an elevated child
          $null = $run.Handle
          $run.WaitForExit()
          Get-Content -LiteralPath $log -Encoding utf8
          exit $run.ExitCode
        ''} $out/launch.ps1
        cp ${fonts}/share/fonts/truetype/* ${fonts}/share/windows/fonts.json $out/fonts/
      '';
      prlctl = "${app.path}/Contents/MacOS/prlctl";
    in
    {
      home.packages =
        lib.optional (
          app != null && lib.meta.availableOn pkgs.stdenv.hostPlatform pkgs.local.pdfm-mcp
        ) pkgs.local.pdfm-mcp
        ++ lib.optional (app != null) (
          pkgs.writeShellApplication {
            name = "windows-setup";
            meta.description = "Apply the Parallels host, VM, and Windows guest configuration";
            runtimeInputs = [
              pkgs.coreutils
              pkgs.jq
              pkgs.local.tscli
              pkgs._1password-cli
              pkgs.curl
              pkgs.netcat
            ];
            text = ''
              vm=${lib.escapeShellArg vm.name}
              prl() { ${lib.escapeShellArg prlctl} "$@"; }
              guest() { prl exec "$vm" "$@"; }
              stage=$(mktemp -d)
              share=${lib.escapeShellArg share}
              trap 'prl set "$vm" --shf-host-del "$share" >/dev/null 2>&1; rm -rf -- "$stage"' EXIT
              cp -R --no-preserve=mode ${payload}/. "$stage"

              # --- [TOOLCHAIN]

              # Project flakes name their Windows toolchain; WinGet installs each row's newest release
              for dir in ${
                lib.escapeShellArgs (
                  map (repo: "${config.local.host.devRoot}/${repo}") (lib.attrNames user.repositories)
                )
              }; do
                [[ -f $dir/flake.nix ]] || continue
                nix eval --json --impure --expr \
                  "(builtins.getFlake \"git+file://$dir\").legacyPackages.${pkgs.stdenv.hostPlatform.system}.windows-toolchain or { }"
              done | jq -s \
                --argjson packages ${lib.escapeShellArg (builtins.toJSON packages)} \
                --slurpfile base "$stage/configuration.json" '
                def package($id; $exist): {
                  type: "Microsoft.WinGet/Package", name: $id, dependsOn: ["winget"],
                  properties: ({id: $id, source: "winget", acceptAgreements: true} + if $exist then {useLatest: true} else {_exist: false} end),
                };
                (add // {}) as $chain
                | $base[0] | .resources += [
                    ($packages.present[] | package(.; true)),
                    ($packages.absent[] | package(.; false)),
                    ($chain | to_entries[] | select($packages.toolchain[.key]) | $packages.toolchain[.key] as $id
                      | (.value | if type == "array" then .[] else . end) as $version
                      | package($id | sub("\\{major\\}"; $version | split(".")[0]); true))
                  ]
                | .resources |= unique_by(.name)' > "$stage/configuration.winget"

              # --- [HOST]

              ${lib.escapeShellArg "${app.path}/Contents/MacOS/prlsrvctl"} set ${lib.escapeShellArgs server} >/dev/null
              case $(prl status "$vm") in
                *running) prl stop "$vm" ;;
                *suspended | *paused) prl resume "$vm" && prl stop "$vm" ;;
              esac
              prl set "$vm" ${
                lib.cli.toCommandLineShell (option: {
                  option = "--${option}";
                  sep = null;
                  explicitBool = false;
                }) vm.settings
              } --shf-host-add "$share" --path "$stage" --mode ro
              info=$(prl list -i "$vm")
              [[ $info != *"  cdrom0 "* ]] || prl set "$vm" --device-del cdrom0
              [[ $info == *"  hdd1 "* ]] || prl set "$vm" --device-add hdd --type expand --size ${toString vm.devDrive.sizeMiB} --iface sata
              shopt -s nullglob
              shared=()
              folders=(${
                lib.concatMapStringsSep " " (glob: lib.replaceStrings [ " " ] [ "\\ " ] glob) vm.folders
              })
              for path in "''${folders[@]}"; do
                [[ -d $path ]] || continue
                shared+=("$path")
                name=''${path##*/}
                prl set "$vm" --shf-host-set "$name" --path "$path" --mode rw --enable >/dev/null 2>&1 \
                  || prl set "$vm" --shf-host-add "$name" --path "$path" --mode rw
              done
              printf '%s\n' "''${shared[@]##*/}" | jq -R . | jq -s --slurpfile setup "$stage/setup.json" \
                '. as $names | $setup[0] | .pins = ($names | map("\\\\Mac\\" + .))' > "$stage/setup.json.new"
              mv "$stage/setup.json.new" "$stage/setup.json"
              prl start "$vm"
              # Parallels Tools drops early exec sessions after boot, so the idempotent SYSTEM bootstrap retries until it lands
              until guest --current-user cmd /c ver >/dev/null 2>&1 && guest powershell -NoProfile -Command \
                "Set-ItemProperty HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System ConsentPromptBehaviorAdmin 0" >/dev/null 2>&1; do
                ((SECONDS < 600)) || exit 69
                sleep 5
              done

              # --- [GUEST]

              # Google's evergreen MSI outruns the winget-pkgs hash; WinGet allows the override only unelevated
              guest --current-user cmd /c 'winget list --id Google.Chrome --exact >nul || winget install --id Google.Chrome --exact --silent --ignore-security-hash --accept-package-agreements --accept-source-agreements --disable-interactivity'
              # Elevated units fail from the Parallels Tools session; consent-free RunAs runs the whole setup elevated
              guest --current-user powershell -NoProfile -ExecutionPolicy Bypass -File "\\\\Mac\\$share\\launch.ps1" || status=$?

              # --- [TAILNET]

              # Device provisioning: one browser consent makes a user-owned node, https://tailscale.com/docs/features/oauth-apps/device-provisioning
              tailscale='C:\Program Files\Tailscale\tailscale.exe'
              enroll() {
                local secret client state consent listener request query pair token redirect=http://127.0.0.1:${toString vm.consentPort}/callback
                local -A params
                secret=$(op read ${lib.escapeShellArg (user.onePassword.ref "TAILSCALE_DEVICE_PROVISIONING_SECRET/credential")})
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
              exit "''${status:-0}"
            '';
          }
        );

      # --- [LAUNCHD]

      # Idle sleep would suspend the VM under agents working in its Space; held only while the VM runs
      launchd.agents.parallels-awake = lib.mkIf (app != null) {
        enable = true;
        config = {
          ProgramArguments = [
            "/bin/bash"
            "-c"
            "until pid=$(/usr/bin/pgrep -nx prl_vm_app); do sleep 30; done; exec /usr/bin/caffeinate -i -w \"$pid\""
          ];
          KeepAlive = true;
          ProcessType = "Background";
        };
      };

      # --- [DEFAULTS]

      targets.darwin.defaults = lib.mkIf (app != null) {
        "com.parallels.Parallels Desktop" = {
          "Application preferences.Check for updates" = 2;
          "Application preferences.Download updates automatically" = 1;
          "ProductPromo.ForcePromoOff" = 1;
          "WelcomeScreenPromo.PromoOff" = 1;
        };
      };
    };
}
