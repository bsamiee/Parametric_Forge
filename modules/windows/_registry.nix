{
  lib,
  config,
  environmentKey,
  packageRoot,
  t3,
  tailnetPolicy,
  vm,
  paths,
  pwsh,
  row,
  sccache,
  toolchains,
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
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\Edge" = {
    StartupBoostEnabled = 0;
    BackgroundModeEnabled = 0;
  };
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\EdgeUpdate".CreateDesktopShortcutDefault = 0;
  "HKLM\\SOFTWARE\\Microsoft\\WindowsUpdate\\UX\\Settings".IsContinuousInnovationOptedIn = 1;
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
  ${environmentKey} =
    lib.filterAttrs (name: _: lib.hasInfix "TELEMETRY" name) config.home.sessionVariables
    // lib.getAttrs [
      "DOTNET_CLI_USE_MSBUILD_SERVER"
      "DOTNET_CLI_WORKLOAD_UPDATE_NOTIFY_DISABLE"
      "DOTNET_NOLOGO"
      "DOTNET_SKIP_WORKLOAD_INTEGRITY_CHECK"
      "POWERSHELL_UPDATECHECK"
    ] config.home.sessionVariables
    |> lib.mapAttrs (_: toString)
    |> lib.mergeAttrs (
      {
        POWERSHELL_TELEMETRY_OPTOUT = "1";
      }
      // lib.genAttrs (lib.concatMap (launchers: launchers (lib.systems.elaborate row.system)) (
        lib.catAttrs "launchers" (lib.attrValues toolchains)
      )) (_: sccache.meta.mainProgram)
      // toolchains.node.settings
      // sccache.settings
      // lib.optionalAttrs (row.dockerUrl != null) { DOCKER_HOST = row.dockerUrl; }
      // lib.mapAttrs (_: dir: "${packageRoot}\\${dir}") {
        NUGET_PACKAGES = "nuget";
        PNPM_CONFIG_STORE_DIR = "pnpm-store";
        npm_config_cache = "npm";
        SCCACHE_DIR = "sccache";
        SCOOP_CACHE = "scoop";
        UV_CACHE_DIR = "uv";
      }
    );
  "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System" = {
    EnableLUA = 1;
    ConsentPromptBehaviorAdmin = 0;
    PromptOnSecureDesktop = 0;
    TypeOfAdminApprovalMode = 1;
  };
  "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\AppModelUnlock".AllowDevelopmentWithoutDevLicense =
    1;
  "HKLM\\SYSTEM\\CurrentControlSet\\Control\\FileSystem".LongPathsEnabled = 1;
  "HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Sudo".Enabled = 3;
  "HKLM\\SOFTWARE\\OpenSSH".DefaultShell = pwsh.exe;
  "HKLM\\SOFTWARE\\Policies\\T3Tools\\T3Code".Policy = builtins.toJSON (
    t3.policy row config.local.user
  );
  "HKLM\\SOFTWARE\\Policies\\Tailscale" = tailnetPolicy // {
    UnattendedMode = "always";
    OnboardingFlow = "hide";
    InstallUpdates = "always";
    Hostname = vm.hostname;
  };
  "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\CabinetState".FullPath = 1;
  "HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\HideDesktopIcons\\NewStartPanel" = {
    "{645FF040-5081-101B-9F08-00AA002F954E}" = 1;
    "{dede6ed1-7013-4991-b269-775ec466900f}" = 1;
  };
  "HKLM\\SOFTWARE\\Policies\\Google\\Chrome" = {
    BrowserSignin = 2;
    PromotionsEnabled = 0;
    PrivacySandboxPromptEnabled = 0;
    ExtensionSettings = builtins.toJSON {
      gejiddohjgogedgjnonbofjigllpkmbf = {
        installation_mode = "force_installed";
        update_url = "https://clients2.google.com/service/update2/crx";
        toolbar_pin = "force_pinned";
      };
    };
  };
  "HKLM\\SOFTWARE\\Policies\\Microsoft\\Windows\\Explorer" = {
    StartLayoutFile = paths.taskbar;
    LockedStartLayout = 1;
    ConfigureStartPins = 1;
    ConfigureStartPinsJSON = paths.start;
  };
  "HKCU\\Control Panel\\Desktop".FontSmoothingType = 1;
  "HKCU\\Software\\Microsoft\\Avalon.Graphics\\DISPLAY1".ClearTypeLevel = 0;
  "HKCU\\Control Panel\\Desktop\\PerMonitorSettings\\PRL50005001_06_07DD_49^4C08F40EDCE20CB330769518BE462964".DpiValue =
    4294967291;
  "HKCU\\Software\\Sysinternals\\ZoomIt".EulaAccepted = 1;
  "HKCU\\Control Panel\\Cursors".CursorBaseSize = 32;
  "HKCU\\Software\\Microsoft\\Accessibility".CursorSize = 1;
}
//
  lib.optionalAttrs (config.targets.darwin.defaults.NSGlobalDomain.AppleICUForce24HourTime or false)
    {
      "HKCU\\Control Panel\\International" = {
        sShortTime = "HH:mm";
        sTimeFormat = "HH:mm:ss";
        iTime = "1";
      };
    }
