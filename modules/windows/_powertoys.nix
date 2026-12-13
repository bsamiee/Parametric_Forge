{ lib }:
let
  hotkey =
    mods: code:
    lib.genAttrs [ "win" "ctrl" "alt" "shift" ] (mod: lib.elem mod mods) // { inherit code; };
  value = v: { value = v; };
  digits = lib.genList (n: toString (n + 1)) 9;
  guid =
    text:
    builtins.hashString "sha256" text
    |> builtins.match "(.{8})(.{4})(.{4})(.{4})(.{12}).*"
    |> lib.concatStringsSep "-";
  cmdpal = "%LOCALAPPDATA%\\Packages\\Microsoft.CommandPalette_8wekyb3d8bbwe\\LocalState";

  # --- [SETTINGS] -----------------------------------------------------------------------

  # DSC settings units replace a whole module with its class defaults plus these values
  settings = {
    App = {
      startup = true;
      run_elevated = true;
      include_prerelease_updates = true;
      show_new_updates_toast_notification = false;
      show_whats_new_after_updates = false;
      enable_experimentation = false;
      enabled = {
        "Keyboard Manager" = true;
        TextExtractor = true;
        AdvancedPaste = true;
        Hosts = true;
        RegistryPreview = true;
        EnvironmentVariables = true;
        NewPlus = true;
        Workspaces = true;
        ZoomIt = true;
        AltWindowCycle = true;
        AutoHideCursor = true;
        # Power policy keeps the guest awake; macOS owns cursor finding and highlighting
        Awake = false;
        FindMyMouse = false;
        MouseHighlighter = false;
        # PowerShell profile has one owner, the guest DSC profile unit
        CmdNotFound = false;
      };
    };
    AdvancedPaste.properties = {
      ShowAIPaste = value false;
      paste-as-plain-hotkey = hotkey [ "win" "alt" "shift" ] 86;
    };
    AlwaysOnTop.properties.sound-enabled = value false;
    ColorPicker.properties.visiblecolorformats =
      lib.mapAttrs
        (_: format: {
          Key = true;
          Value = format;
        })
        {
          HEX = "%Rex%Grx%Blx";
          RGB = "rgb(%Re, %Gr, %Bl)";
          HSL = "hsl(%Hu, %Sl%, %Ll%)";
          Oklch = "oklch(%Lo, %Oc, %Oh)";
        };
    Hosts.properties.ShowStartupWarning = value false;
    # Win+Shift+T belongs to the Mac reopen-tab chord
    PowerOCR.properties.ActivationShortcut = hotkey [ "win" "shift" ] 79;
    RegistryPreview.properties.default_reg_app = true;
    # Ctrl+digit stays with application tab selection
    ZoomIt.properties =
      [
        "ToggleKey"
        "DrawToggleKey"
        "BreakTimerKey"
        "LiveZoomToggleKey"
        "RecordToggleKey"
        "SnipToggleKey"
        "DemoTypeToggleKey"
        "SnipPanoramaToggleKey"
        "MirrorToggleKey"
      ]
      |> lib.imap1 (n: key: lib.nameValuePair key (value (hotkey [ "ctrl" "alt" "shift" ] (48 + n))))
      |> lib.listToAttrs;
  };

  # --- [KEYBOARD_MANAGER] ---------------------------------------------------------------

  # Mac Command chords arrive as Win chords wherever Parallels has no translation of its own
  shortcuts = lib.mapAttrsToList (from: to: { inherit from to; }) (
    {
      "Win+T" = "Ctrl+T";
      "Win+Shift+T" = "Ctrl+Shift+T";
      "Win+N" = "Ctrl+N";
      "Win+Shift+N" = "Ctrl+Shift+N";
      "Win+W" = "Ctrl+W";
      "Win+R" = "Ctrl+R";
      "Win+O" = "Ctrl+O";
      "Win+K" = "Ctrl+K";
      "Win+B" = "Ctrl+B";
      "Win+I" = "Ctrl+I";
      "Win+U" = "Ctrl+U";
      "Win+Q" = "Alt+F4";
      "Win+G" = "F3";
      "Win+Shift+G" = "Shift+F3";
      "Win+Shift+Z" = "Ctrl+Y";
      "Win+Comma" = "Ctrl+Comma";
      "Win+Slash" = "Ctrl+Slash";
      "Win+Equals" = "Ctrl+Equals";
      "Win+Minus" = "Ctrl+Minus";
      "Win+0" = "Ctrl+0";
      "Win+LBracket" = "Alt+Left";
      "Win+RBracket" = "Alt+Right";
      "Win+Shift+LBracket" = "Ctrl+Shift+Tab";
      "Win+Shift+RBracket" = "Ctrl+Tab";
      "Win+Left" = "Home";
      "Win+Right" = "End";
      "Win+Up" = "Ctrl+Home";
      "Win+Down" = "Ctrl+End";
      "Win+Shift+Left" = "Shift+Home";
      "Win+Shift+Right" = "Shift+End";
      "Win+Shift+Up" = "Ctrl+Shift+Home";
      "Win+Shift+Down" = "Ctrl+Shift+End";
      "Alt+Left" = "Ctrl+Left";
      "Alt+Right" = "Ctrl+Right";
      "Alt+Shift+Left" = "Ctrl+Shift+Left";
      "Alt+Shift+Right" = "Ctrl+Shift+Right";
      "Alt+Backspace" = "Ctrl+Backspace";
      "Alt+Delete" = "Ctrl+Delete";
    }
    // lib.genAttrs' digits (d: lib.nameValuePair "Win+${d}" "Ctrl+${d}")
  );

  # --- [COMMAND_PALETTE] ----------------------------------------------------------------

  palette = {
    Hotkey = hotkey [ "alt" ] 32;
    ShowSystemTrayIcon = false;
    SummonOn = "ToFocusedWindow";
    AutoGoHomeInterval = "00:00:00";
    EscapeKeyBehaviorSetting = "AlwaysGoBack";
    CommandHotkeys = [
      {
        CommandId = "com.microsoft.cmdpal.clipboardHistory";
        Hotkey = hotkey [ "ctrl" "alt" "shift" ] 86;
      }
    ];
    ProviderSettings."com.microsoft.cmdpal.builtin.calculator".FallbackCommands."com.microsoft.cmdpal.builtin.calculator.fallback".IncludeInGlobalResults =
      true;
  };
  # Raycast quicklinks whose targets exist in the guest
  bookmarks = {
    "Figma Apple Tech Kits" = "https://www.figma.com/files/team/1712728509195918670/folder/709025859";
    "Figma Design Systems" = "https://www.figma.com/files/team/1712728509195918670/folder/709025317";
    "Figma Team Recents" = "https://www.figma.com/files/team/1712728509195918670/recents-and-sharing";
    Downloads = "%USERPROFILE%\\Downloads";
  };

  # --- [FANCYZONES] ---------------------------------------------------------------------

  # FancyZones applies default layouts only to work areas without one, so this unit precedes the PowerToys install
  layouts = builtins.toJSON {
    default-layouts = [
      {
        monitor-configuration = "horizontal";
        layout = {
          type = "columns";
          zone-count = 2;
          show-spacing = false;
        };
      }
    ];
  };
  layoutsFile = "([Environment]::ExpandEnvironmentVariables('%LOCALAPPDATA%\\Microsoft\\PowerToys\\FancyZones\\default-layouts.json'))";
in
{
  executable = "%ProgramFiles%\\PowerToys\\PowerToys.exe";
  processes = [
    "PowerToys.exe"
    "Microsoft.CmdPal.UI.exe"
  ];
  resources =
    lib.mapAttrsToList (module: settings: {
      type = "Microsoft.PowerToys/${module}Settings";
      name = "${module}Settings";
      dependsOn = [ "Microsoft.PowerToys" ];
      properties = { inherit settings; };
    }) settings
    ++ [
      {
        type = "Microsoft.PowerToys/KeyboardManagerProfile";
        name = "KeyboardManagerProfile";
        dependsOn = [ "Microsoft.PowerToys" ];
        properties.profile = { inherit shortcuts; };
      }
      {
        type = "Microsoft.DSC.Transitional/PowerShellScript";
        name = "FancyZonesDefaultLayouts";
        properties = {
          testScript = "(Get-Content -Raw -LiteralPath ${layoutsFile} -ErrorAction Ignore) -eq '${layouts}'";
          setScript = "$file = ${layoutsFile}; $null = New-Item -ItemType Directory -Force (Split-Path $file); Set-Content -LiteralPath $file -Value '${layouts}' -NoNewline";
        };
      }
    ];
  merge = {
    "${cmdpal}\\settings.json" = palette;
    "${cmdpal}\\websearch.settings.json" = {
      "websearch.GlobalIfURI" = true;
      "websearch.CustomSearchUri" = "https://www.google.com/search";
    };
    "${cmdpal}\\bookmarks.json".Data = lib.mapAttrsToList (Name: Bookmark: {
      Id = guid Name;
      inherit Name Bookmark;
    }) bookmarks;
  };
}
