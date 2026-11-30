{
  config,
  lib,
  pkgs,
  ...
}: let
  launcherSettings = "${config.home.homeDirectory}/Library/Application Support/Epic/EpicGamesLauncher/Saved/Config/MacEditor/GameUserSettings.ini";
  autoUpdate = "^(ue:[^:]+:UE_[0-9]+\\.[0-9]+_AutoUpdate)=False$";
in {
  home = {
    file = {
      "Library/Application Support/Unreal Engine/UnrealBuildTool/BuildConfiguration.xml".text = ''
        <?xml version="1.0" encoding="utf-8" ?>
        <Configuration xmlns="https://www.unrealengine.com/BuildConfiguration">
          <BuildConfiguration>
            <bAllowUBAExecutor>false</bAllowUBAExecutor>
          </BuildConfiguration>
        </Configuration>
      '';
      "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEngine.ini".text = ''
        [/Script/PythonScriptPlugin.PythonScriptPluginSettings]
        bRemoteExecution=True

        [Core.Log]
        LogPython=Verbose
        LogPythonRemoteExecution=Verbose
        LogModelContextProtocol=Verbose
        LogRemoteControl=Verbose
      '';
      "Library/Application Support/Epic/Unreal Engine/Engine/Config/UserEditorPerProjectUserSettings.ini".text = ''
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
    activation.setUnrealEngineAutoUpdate = lib.hm.dag.entryAfter ["writeBoundary"] ''
      launcher=${lib.escapeShellArg launcherSettings}
      if [ -f "$launcher" ] && /usr/bin/grep -qE ${lib.escapeShellArg autoUpdate} "$launcher"; then
        if /usr/bin/pgrep -qf 'Epic Games Launcher\.app/Contents/MacOS/'; then
          noteEcho "Epic Games Launcher is running: engine auto-update waits for the next switch"
        else
          run ${lib.getExe pkgs.sd} ${lib.escapeShellArg "(?m)${autoUpdate}"} '$1=True' "$launcher"
        fi
      fi
    '';
  };
}
