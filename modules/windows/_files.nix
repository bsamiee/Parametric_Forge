{
  lib,
  pkgs,
  codexSettings,
  hmConfig,
  managedSettings,
  renderKnownHosts,
  renderSshConfig,
  renderSshdConfig,
  site,
  sshKnownHosts,
  sshLoginKeys,
  tailscaledEnv,
  theme,
  user,
  session,
  row,
  share,
  paths,
  pins,
}:
let
  toml = pkgs.formats.toml { };
  json = pkgs.formats.json { };
  host = row // {
    devRoot = lib.replaceStrings [ "{homePosix}" ] [ "{home}" ] row.devRoot;
  };
  openssh = "C:/Program Files/OpenSSH";
  portable =
    let
      hostPath =
        value:
        builtins.isString value
        && (
          value == "osxkeychain"
          || lib.hasInfix "${builtins.storeDir}/" value
          || lib.any (prefix: lib.hasPrefix prefix value) [
            "/Applications/"
            hmConfig.home.homeDirectory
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
  windowsTheme =
    let
      mode = lib.strings.toSentenceCase theme.polarity;
    in
    lib.generators.toINI { } {
      Theme.DisplayName = lib.strings.toSentenceCase theme.name;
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
  theme = {
    target = "%LOCALAPPDATA%\\Microsoft\\Windows\\Themes\\${share}\\${theme.name}-${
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
    "%ProgramData%\\ssh\\sshd_config" = pkgs.writeText "sshd_config" (
      renderSshdConfig site
      + ''
        HostKey __PROGRAMDATA__/ssh/ssh_host_ed25519_key
        PasswordAuthentication no
        Include "${openssh}/sshd_config_default"
      ''
    );
    "%ProgramData%\\ssh\\administrators_authorized_keys" = pkgs.writeText "authorized_keys" (
      lib.concatLines (sshLoginKeys { inherit site user; })
    );
    "%ProgramData%\\ssh\\ssh_known_hosts" = pkgs.writeText "ssh_known_hosts" (
      renderKnownHosts (sshKnownHosts site)
    );
    "%ProgramData%\\ssh\\ssh_config" = pkgs.writeText "ssh_config" (renderSshConfig site row);
    "%ProgramData%\\Tailscale\\tailscaled-env.txt" = pkgs.writeText "tailscaled-env.txt" (
      crlf "${tailscaledEnv}\n"
    );
    "%ProgramData%\\OpenAI\\Codex\\config.toml" = toml.generate "codex-config.toml" (
      codexSettings host user { }
    );
    "%ProgramFiles%\\ClaudeCode\\managed-settings.json" =
      json.generate "managed-settings.json" managedSettings.claude;
    "%ProgramData%\\T3Code\\policy.json" = json.generate "policy.json" (managedSettings.t3 host user);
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
      toml.generate "starship.toml" hmConfig.programs.starship.settings;
    "%USERPROFILE%\\.config\\atuin\\config.toml" = toml.generate "atuin.toml" (
      (removeAttrs (portable hmConfig.programs.atuin.settings) [
        "daemon"
        "output"
      ])
      // {
        search_mode = "fuzzy";
        sync_address = site.network.services.atuin.url;
      }
    );
    "%USERPROFILE%\\.config\\atuin\\themes\\${theme.name}.toml" =
      toml.generate "atuin-theme.toml" hmConfig.programs.atuin.themes.${theme.name};
    "%USERPROFILE%\\.gitconfig" = pkgs.writeText "gitconfig" (
      lib.generators.toGitINI (
        lib.recursiveUpdate (portable (removeAttrs hmConfig.programs.git.iniContent [ "alias" ])) {
          user.signingKey = "~/.ssh/${baseNameOf row.keys.identityFile}";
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
    "%USERPROFILE%\\.config\\git\\ignore" = pkgs.writeText "git-ignore" (
      lib.concatLines hmConfig.programs.git.ignores
    );
    "%USERPROFILE%\\.config\\git\\allowed_signers" = pkgs.writeText "allowed-signers" (
      hmConfig.programs.git.signing.allowedSigners
    );
    "%DOCUMENTS%\\PowerShell\\profile.ps1" = pkgs.writeText "profile.ps1" ''
      & '${session}'
      ${builtins.readFile ../shell/powershell/profile.ps1}
    '';
    "%LOCALAPPDATA%\\Microsoft\\Windows Terminal\\Fragments\\${share}\\theme.json" =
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
  }
  // lib.mapAttrs' (
    name: context:
    lib.nameValuePair
      "%USERPROFILE%\\.docker\\contexts\\meta\\${builtins.hashString "sha256" name}\\meta.json"
      (json.generate "docker-context.json" (context // { Name = name; }))
  ) row.dockerContexts;
}
