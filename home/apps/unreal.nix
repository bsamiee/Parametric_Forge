{
  config,
  lib,
  pkgs,
  ...
}:
let
  launcherSettings = "${config.home.homeDirectory}/Library/Application Support/Epic/EpicGamesLauncher/Saved/Config/MacEditor/GameUserSettings.ini";
  autoUpdate = "^(ue:[^:]+:UE_[0-9]+\\.[0-9]+_AutoUpdate)=False$";
  pin = (import ../../overlays/manifest.nix).extensions.unreal-modules.rows.debugpy;
  debugpy = pkgs.runCommand "unreal-debugpy-${pin.version}" { nativeBuildInputs = [ pkgs.unzip ]; } ''
    unzip -q ${pkgs.fetchurl { inherit (pin) url hash; }} 'debugpy/*' -d "$out"
  '';
in
{
  home = {
    file = {
      "Library/Application Support/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".text = ''
        <?xml version="1.0" encoding="utf-8" ?>
        <Configuration xmlns="https://www.unrealengine.com/BuildConfiguration">
          <BuildConfiguration>
            <bAllowUBAExecutor>false</bAllowUBAExecutor>
            <bUseDSYMFiles>true</bUseDSYMFiles>
          </BuildConfiguration>
        </Configuration>
      '';
      "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEngine.ini".text = ''
        [/Script/PythonScriptPlugin.PythonScriptPluginSettings]
        bRemoteExecution=True
        +AdditionalPaths=(Path="${debugpy}")

        [Core.Log]
        LogPython=Verbose
        LogPythonRemoteExecution=Verbose
        LogModelContextProtocol=Verbose
        LogRemoteControl=Verbose
      '';
      "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorPerProjectUserSettings.ini".text =
        ''
          [/Script/PythonScriptPlugin.PythonScriptPluginUserSettings]
          bDeveloperMode=True
          TypeHintingMode=TypeChecker

          [/Script/ModelContextProtocolEngine.ModelContextProtocolSettings]
          bAutoStartServer=True
        '';
      "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorSettings.ini".text = ''
        [/Script/UnrealEd.CrashReportsPrivacySettings]
        bSendUnattendedBugReports=False

        [/Script/UnrealEd.AnalyticsPrivacySettings]
        bSendUsageData=False
      '';
    };
    activation.setUnrealEngineAutoUpdate = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
      launcher=${lib.escapeShellArg launcherSettings}
      if [ -f "$launcher" ] && /usr/bin/grep -qE ${lib.escapeShellArg autoUpdate} "$launcher" && ! /usr/bin/pgrep -qf 'Epic Games Launcher\.app/Contents/MacOS/'; then
        run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?m)${autoUpdate}"} '$1=True' "$launcher"
      fi
    '';
  };
}
