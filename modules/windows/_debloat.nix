# Win11Debloat config: https://github.com/Raphire/Win11Debloat
{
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
}
