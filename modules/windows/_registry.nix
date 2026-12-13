# Values Win11Debloat leaves alone; Group Policy keys where Pro honors them
{
  lib,
  config,
  vm,
  paths,
  home,
}:
{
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
  # Edge stays installed (removal is supported only in the EEA) but never runs, pins, or drops shortcuts
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge" = {
    StartupBoostEnabled = 0;
    BackgroundModeEnabled = 0;
  };
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\EdgeUpdate".CreateDesktopShortcutDefault = 0;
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
        SCOOP_CACHE = "scoop";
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
  # Empty desktop: Recycle Bin and the Parallels Tools "Mac Files" namespace item, which prlctl cannot turn off
  "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\HideDesktopIcons\\NewStartPanel" = {
    "{645FF040-5081-101B-9F08-00AA002F954E}" = 1;
    "{dede6ed1-7013-4991-b269-775ec466900f}" = 1;
  };
  # Owner signs in once; force-installed 1Password answers passkey prompts in pages
  "HKLM\\SOFTWARE\\Policies\\Google\\Chrome" = {
    BrowserSignin = 2;
    PromotionsEnabled = 0;
    PrivacySandboxPromptEnabled = 0;
    # 1Password Nightly, the Mac profile's channel
    ExtensionSettings = builtins.toJSON {
      gejiddohjgogedgjnonbofjigllpkmbf = {
        installation_mode = "force_installed";
        update_url = "https://clients2.google.com/service/update2/crx";
        toolbar_pin = "force_pinned";
      };
    };
  };
  # Policy reads this value unexpanded, so the path stays literal
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\System".DefaultAssociationsConfiguration =
    paths.associations;
  # Taskbar and Start pins replace the defaults (Edge, Store) at each sign-in
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Explorer" = {
    StartLayoutFile = paths.taskbar;
    LockedStartLayout = 1;
    ConfigureStartPins = 1;
    ConfigureStartPinsJSON = paths.start;
  };
  # Grayscale smoothing for GDI and DirectWrite suits the resampled Retina frame
  "HKCU\\Control Panel\\Desktop".FontSmoothingType = 1;
  "HKCU\\Software\\Microsoft\\Avalon.Graphics\\DISPLAY1".ClearTypeLevel = 0;
  # Owner-chosen 150% on the Parallels display: three steps below the 300% Windows recommends
  "HKCU\\Control Panel\\Desktop\\PerMonitorSettings\\PRL50005001_06_07DD_49^4C08F40EDCE20CB330769518BE462964".DpiValue =
    4294967291;
  # PowerToys ZoomIt is the Sysinternals build, whose first launch otherwise stops on a license dialog
  "HKCU\\Software\\Sysinternals\\ZoomIt".EulaAccepted = 1;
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
    }
