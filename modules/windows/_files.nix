# Guest files keyed by target path; Mac host paths and macOS helpers stay on the Mac
{
  lib,
  pkgs,
  config,
  paths,
  pins,
}:
let
  inherit (config.local) theme user;
  toml = pkgs.formats.toml { };
  json = pkgs.formats.json { };
  atuin = config.programs.atuin.package.configuration;
  openssh = "C:/Program Files/OpenSSH";
  portable =
    let
      hostPath =
        value:
        builtins.isString value
        && (
          value == "osxkeychain"
          || lib.any (prefix: lib.hasPrefix prefix value) [
            "/nix/"
            "/Applications/"
            config.home.homeDirectory
          ]
        );
      clean =
        tree:
        lib.filterAttrs (_: value: lib.isAttrs value || !lib.any hostPath (lib.toList value)) tree
        |> lib.mapAttrs (_: value: { set = clean value; }.${builtins.typeOf value} or value)
        |> lib.filterAttrs (_: value: value != { });
    in
    clean;
  crlf = lib.replaceStrings [ "\n" ] [ "\r\n" ];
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
    |> crlf;
  sshClient = removeAttrs config.programs.ssh.settings."*".data [ "ControlPath" ];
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
{
  # Content-named file, so a palette change is a new CurrentTheme
  theme = {
    target = "%LOCALAPPDATA%\\Microsoft\\Windows\\Themes\\windows-setup\\${theme.name}-${
      builtins.substring 0 8 (builtins.hashString "sha256" windowsTheme)
    }.theme";
    source = pkgs.writeText "windows.theme" windowsTheme;
  };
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
  files = {
    "%ProgramData%\\ssh\\sshd_config" = pkgs.writeText "sshd_config" ''
      PasswordAuthentication no
      Subsystem sftp sftp-server.exe
      Match Group administrators
        AuthorizedKeysFile __PROGRAMDATA__/ssh/administrators_authorized_keys
    '';
    "%ProgramData%\\ssh\\administrators_authorized_keys" =
      pkgs.writeText "authorized_keys" "${user.sshPublicKey}\n";
    # Tailscale logging off, as on the Mac
    "%ProgramData%\\Tailscale\\tailscaled-env.txt" =
      pkgs.writeText "tailscaled-env.txt" "TS_NO_LOGS_NO_SUPPORT=true\r\n";
    ${paths.associations} = pkgs.writeText "default-associations.xml" ''
      <?xml version="1.0" encoding="UTF-8"?>
      <DefaultAssociations>
      ${
        lib.concatMapAttrsStringSep ""
          (id: progId: ''
            <Association Identifier="${id}" ProgId="${progId}" ApplicationName="Google Chrome" />
          '')
          (
            {
              ".pdf" = "ChromePDF";
            }
            // lib.genAttrs [
              ".htm"
              ".html"
              ".xhtml"
              ".svg"
              ".webp"
              "http"
              "https"
            ] (_: "ChromeHTML")
          )
      }</DefaultAssociations>
    '';
    ${paths.taskbar} = pkgs.writeText "taskbar-layout.xml" ''
      <?xml version="1.0" encoding="utf-8"?>
      <LayoutModificationTemplate xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification" xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout" xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout" Version="1">
        <CustomTaskbarLayoutCollection PinListPlacement="Replace">
          <defaultlayout:TaskbarLayout>
            <taskbar:TaskbarPinList>
      ${
        lib.concatMapStrings (lib.concatMapAttrsStringSep "" (
          kind: id:
          {
            link = "        <taskbar:DesktopApp DesktopApplicationLinkPath=\"${id}\" />\n";
            app = "        <taskbar:UWA AppUserModelID=\"${id}\" />\n";
          }
          .${kind}
        )) pins
      }      </taskbar:TaskbarPinList>
          </defaultlayout:TaskbarLayout>
        </CustomTaskbarLayoutCollection>
      </LayoutModificationTemplate>
    '';
    ${paths.start} = json.generate "start-pins.json" {
      pinnedList = map (lib.mapAttrs' (
        kind:
        lib.nameValuePair
          {
            link = "desktopAppLink";
            app = "packagedAppId";
          }
          .${kind}
      )) pins;
    };
    "%USERPROFILE%\\.config\\starship.toml" =
      toml.generate "starship.toml" config.programs.starship.settings;
    "%USERPROFILE%\\.config\\atuin\\config.toml" = toml.generate "atuin.toml" (portable atuin.settings);
    "%USERPROFILE%\\.config\\atuin\\themes\\${theme.name}.toml" =
      toml.generate "atuin-theme.toml" atuin.constructFiles.theme.value;
    # Guest git signs and pushes through the 1Password agent on the OpenSSH pipe
    "%USERPROFILE%\\.gitconfig" = pkgs.writeText "gitconfig" (
      lib.generators.toGitINI (
        lib.recursiveUpdate (portable (removeAttrs config.programs.git.iniContent [ "alias" ])) {
          core = {
            autocrlf = false;
            longpaths = true;
            symlinks = true;
            sshCommand = "'${openssh}/ssh.exe'";
          };
          gpg.ssh = {
            program = "${openssh}/ssh-keygen.exe";
            allowedSignersFile = "~/.config/git/allowed_signers";
          };
        }
      )
    );
    "%USERPROFILE%\\.config\\git\\ignore" = config.xdg.configFile."git/ignore".source;
    "%USERPROFILE%\\.config\\git\\allowed_signers" = config.xdg.configFile."git/allowed_signers".source;
    "%LOCALAPPDATA%\\1Password\\config\\ssh\\agent.toml" =
      config.xdg.configFile."1Password/ssh/agent.toml".source;
    "%USERPROFILE%\\.ssh\\config" = pkgs.writeText "ssh_config" (
      lib.concatLines (
        [ sshClient.header ]
        ++ lib.mapAttrsToList (
          key: value: "  ${key} ${if builtins.isBool value then lib.boolToYesNo value else toString value}"
        ) (removeAttrs sshClient [ "header" ])
      )
    );
    # Cached inits absent until the first apply; the profile then starts without them
    "%DOCUMENTS%\\PowerShell\\profile.ps1" = pkgs.writeText "profile.ps1" ''
      Set-PSReadLineOption -EditMode Emacs -HistoryNoDuplicates
      Set-PSReadLineKeyHandler -Key Tab -Function MenuComplete
      Set-PSReadLineKeyHandler -Key PageUp -Function BeginningOfHistory
      Set-PSReadLineKeyHandler -Key PageDown -Function EndOfHistory
      Get-Item -LiteralPath "$env:LOCALAPPDATA\starship\init.ps1", "$env:LOCALAPPDATA\atuin\init.ps1" -ErrorAction Ignore | ForEach-Object { . $_.FullName }
    '';
    "%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\Fragments\\windows-setup\\theme.json" =
      json.generate "terminal-theme.json"
        {
          schemes = [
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
                lib.zipListsWith (slot: color: lib.nameValuePair slot color.hex) (
                  slots ++ map (slot: "bright${lib.strings.toSentenceCase slot}") slots
                ) (theme.ansi.normal ++ theme.ansi.bright)
              )
            )
          ];
        };
  };
}
