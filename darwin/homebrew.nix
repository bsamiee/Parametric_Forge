{
  config,
  host,
  lib,
  pkgs,
  toolchainEnv,
  ...
}:
let
  cfg = config.homebrew;
  brewfile = "homebrew/Brewfile";
  user = config.system.primaryUser;
  tap = "bsamiee/parametric-forge";
  tapEtc = "homebrew/tap";
  onePasswordCask = "1password@nightly";
  asUser = "/usr/bin/sudo -u ${user} -H";
  brew = "${asUser} ${cfg.prefix}/bin/brew";
  jq = lib.getExe pkgs.jq;
  greedyCasks = map (cask: cask.name) (lib.filter (cask: cask.greedy == true) cfg.casks);

  latest = name: { latest = name; };
  caskRows = [
    # --- [SYSTEM_CORE_TOOLS]
    (latest "1password@nightly")
    "cleanshot"
    (latest "wezterm@nightly")

    # --- [PRODUCTIVITY_WINDOW_MANAGEMENT]
    "airbuddy"
    "aldente"
    "raycast"

    # --- [BROWSERS_INTERNET]
    "arc"
    "google-chrome"
    "tor-browser"

    # --- [NETWORK]
    "tailscale-app"

    # --- [COMMUNICATION_SOCIAL]
    "discord"
    "microsoft-auto-update"
    "microsoft-teams"
    "superhuman"
    "whatsapp"

    # --- [CLOUD_STORAGE]
    "google-drive"
    "megasync"
    "megacmd-app"
    "onedrive"

    # --- [DEVELOPMENT]
    "visual-studio-code"

    # --- [MEDIA_ENTERTAINMENT]
    "bsamiee/parametric-forge/voicebox"
    "spotify"

    # --- [NOTES_READING]
    "calibre"
    "libreoffice"

    # --- [QUICKLOOK_PLUGINS]
    "syntax-highlight"
    "qlmarkdown"
    "betterzip"
    "suspicious-package"

    # --- [FONTS]
    (latest "font-sf-pro")
    (latest "font-sf-arabic")
    (latest "font-markazi-text")
    (latest "font-reem-kufi")
    (latest "font-qahiri")

    # --- [3D_CREATION]
    (latest "bsamiee/parametric-forge/blender@daily")
    "epic-games"
    "bsamiee/parametric-forge/f3d-app"
    "inkscape"

    # --- [3D_PRINTING]
    "bambu-studio"
    (latest "orcaslicer@nightly")

    # --- [MOTION_AND_REVIEW]
    "bsamiee/parametric-forge/mrv2"

    # --- [VIRTUALIZATION]
    "parallels"

    # --- [UTILITIES_SYSTEM_ENHANCEMENT]
    (latest "karabiner-elements")
  ];
in
{
  # --- [ENVIRONMENT]
  environment = {
    etc = {
      ${brewfile}.text = cfg.brewfile;
      "${tapEtc}/Casks".source = ./casks;
      "homebrew/brew.env".text = ''
        HOMEBREW_BUNDLE_FILE=/etc/${brewfile}
        HOMEBREW_XDG_CONFIG_HOME=${toolchainEnv.sharedEnv.XDG_CONFIG_HOME}
        HOMEBREW_BUNDLE_USER_CACHE=${toolchainEnv.sharedEnv.XDG_CACHE_HOME}/homebrew/bundler
        HOMEBREW_NO_AUTO_UPDATE=1
        HOMEBREW_UPDATE_TO_TAG=1
        HOMEBREW_NO_ANALYTICS=1
        HOMEBREW_NO_ENV_HINTS=1
        HOMEBREW_NO_UPDATE_REPORT_NEW=1
        HOMEBREW_NO_EMOJI=1
        HOMEBREW_NO_ASK=1
        HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1
        HOMEBREW_UPGRADE_GREEDY_CASKS=${
          toString (map (name: lib.last (lib.splitString "/" name)) greedyCasks)
        }
      '';
    };
  };

  # --- [CATALOG_UPDATE]
  launchd.user.agents.brew-update.serviceConfig = {
    Label = "dev.bsamiee.brew-update";
    ProgramArguments = [
      "${cfg.prefix}/bin/brew"
      "update"
      "--quiet"
    ];
    StartInterval = 3600;
    ProcessType = "Background";
    StandardOutPath = "${host.user.home}/Library/Logs/brew-update.log";
    StandardErrorPath = "${host.user.home}/Library/Logs/brew-update.log";
  };

  # --- [AROUND_THE_BUNDLE]
  system.activationScripts.homebrew.text = lib.mkMerge [
    (lib.mkBefore ''
      tap=$(${brew} --repository ${tap})
      if [ "$(/usr/bin/readlink "$tap")" != /etc/${tapEtc} ]; then
        /bin/rm -rf "$tap"
        ${asUser} /bin/mkdir -p "''${tap%/*}"
        ${asUser} /bin/ln -s /etc/${tapEtc} "$tap"
      fi
      uid=$(/usr/bin/id -u ${user})
      appPid() {
        local exe
        exe=$(/usr/bin/plutil -extract CFBundleExecutable raw "$1/Contents/Info.plist" 2>/dev/null) || return 0
        /bin/ps -axo pid=,comm= | /usr/bin/awk -v exe="$1/Contents/MacOS/$exe" '{pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, "")} $0 == exe {print pid}'
      }
      brewBefore=$(${brew} info --json=v2 --installed)
      onePassword=$(${jq} -r '.casks[] | select(.full_token == "${onePasswordCask}") | .artifacts[] | select(has("app")) | .target' <<<"$brewBefore")
      onePasswordPid=$(appPid "$onePassword")
      onePasswordQuit=
      if [ -n "$onePasswordPid" ] && ! ${brew} outdated --cask --greedy --quiet ${onePasswordCask} >/dev/null; then
        onePasswordQuit=1
        for item in "$onePassword"/Contents/Library/LoginItems/*.app; do
          label=gui/$uid/$(/usr/bin/plutil -extract CFBundleIdentifier raw "$item/Contents/Info.plist")
          if /bin/launchctl print "$label" >/dev/null 2>&1; then /bin/launchctl bootout "$label"; fi
        done
        /bin/kill -TERM "$onePasswordPid"
        /usr/bin/caffeinate -w "$onePasswordPid"
      fi
    '')
    (lib.mkAfter ''
      brewAfter=$(${brew} info --json=v2 --installed)
      mapfile -t brewPrune < <(
        printf '%s\n' "$brewBefore" "$brewAfter" \
          | ${jq} -rs '[.[] | (.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest") | [.tap // empty, .token]) | join("/")] | unique[]'
      )
      if [ "''${#brewPrune[@]}" -gt 0 ]; then
        ${brew} cleanup --prune=all "''${brewPrune[@]}"
      fi
      if [ -n "$onePasswordQuit" ] && [ -z "$(appPid "$onePassword")" ]; then
        /bin/launchctl asuser "$uid" ${asUser} /usr/bin/open "$onePassword"
      fi
      ${jq} -r --args '.casks[] | select(.auto_updates != true or IN(.full_token; $ARGS.positional[])) | .artifacts[] | select(has("app")) | .target' ${lib.escapeShellArgs greedyCasks} <<<"$brewAfter" \
        | while IFS= read -r app; do
          pid=$(appPid "$app")
          [ -n "$pid" ] || continue
          [[ $pid =~ ^[0-9]+$ ]] || { echo "skipping $app: more than one process runs it" >&2; continue; }
          running=$(/usr/bin/codesign -dvvv "$pid" 2>&1 | /usr/bin/grep '^CDHash=') || continue
          disk=$(/usr/bin/codesign -dvvv "$app" 2>&1 | /usr/bin/grep '^CDHash=') || continue
          [ "$running" = "$disk" ] && continue
          echo "restarting $app: its running code no longer matches its bundle" >&2
          /bin/launchctl asuser "$uid" ${asUser} /usr/bin/nohup /bin/sh -c \
            '/usr/bin/osascript -e "quit app \"$1\"" && /usr/bin/caffeinate -w "$2" && /usr/bin/open "$1"' \
            sh "$app" "$pid" >/dev/null 2>&1 &
        done
    '')
  ];

  homebrew = {
    enable = true;

    taps = [
      {
        name = tap;
        trusted = true;
      }
    ];

    casks = map (
      row:
      if lib.isAttrs row then
        {
          name = row.latest;
          greedy = true;
        }
      else
        row
    ) caskRows;

    # --- [ACTIVATION_BEHAVIOR]
    onActivation = {
      upgrade = true;
      cleanup = "zap";
      extraFlags = [ "--quiet" ];
    };
  };
}
