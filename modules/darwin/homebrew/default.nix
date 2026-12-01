{
  config,
  lib,
  pkgs,
  ...
}: let
  inherit (lib) mkDefault;
  cfg = config.homebrew;
  brewfile = "homebrew/Brewfile";
  user = config.system.primaryUser;
  userHome = config.home-manager.users.${user};
  tap = "bsamiee/parametric-forge";
  tapEtc = "homebrew/tap";
  greedyCasks = map (cask: cask.name) (lib.filter (cask: cask.greedy == true) cfg.casks);
in {
  imports = [./casks.nix];

  # --- [ENVIRONMENT]
  environment = {
    etc = {
      ${brewfile}.text = cfg.brewfile;
      "${tapEtc}/Casks".source = ../../../Casks;
      "homebrew/brew.env".text = ''
        HOMEBREW_BUNDLE_FILE=/etc/${brewfile}
        HOMEBREW_XDG_CONFIG_HOME=${userHome.xdg.configHome}
        HOMEBREW_UPDATE_TO_TAG=1
        HOMEBREW_NO_ANALYTICS=1
        HOMEBREW_NO_ENV_HINTS=1
        HOMEBREW_NO_UPDATE_REPORT_NEW=1
        HOMEBREW_NO_EMOJI=1
        HOMEBREW_NO_ASK=1
        HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1
        HOMEBREW_UPGRADE_GREEDY_CASKS=${toString (map (name: lib.last (lib.splitString "/" name)) greedyCasks)}
      '';
    };
  };

  # --- [CATALOG_UPDATE]
  launchd.user.agents.brew-update.serviceConfig = {
    Label = "dev.bsamiee.brew-update";
    ProgramArguments = ["${cfg.prefix}/bin/brew" "update" "--quiet"];
    StartInterval = 3600;
    ProcessType = "Background";
    StandardOutPath = "${userHome.home.homeDirectory}/Library/Logs/brew-update.log";
    StandardErrorPath = "${userHome.home.homeDirectory}/Library/Logs/brew-update.log";
  };

  # --- [TAP_LINK_AND_DOWNLOAD_PRUNE]
  # A greedy cask without a version is outdated when its download's hash changes, and Homebrew
  # revalidates its cached download against the server's Last-Modified and size before fetching
  # it again, so that download alone outlives the switch. Every other download of a formula or
  # cask installed before or after the bundle goes, removed rows' included. Names carry their
  # tap, as `brew cleanup` resolves each name as both formula and cask and warns on a rename.
  system.activationScripts.homebrew.text = lib.mkMerge [
    (lib.mkBefore ''
      tap=$(/usr/bin/sudo -u ${user} -H ${cfg.prefix}/bin/brew --repository ${tap})
      if [ "$(/usr/bin/readlink "$tap")" != /etc/${tapEtc} ]; then
        /bin/rm -rf "$tap"
        /usr/bin/sudo -u ${user} /bin/mkdir -p "$(/usr/bin/dirname "$tap")"
        /usr/bin/sudo -u ${user} /bin/ln -s /etc/${tapEtc} "$tap"
      fi
      brewInstalled=$(/usr/bin/sudo -u ${user} -H ${cfg.prefix}/bin/brew info --json=v2 --installed)
    '')
    (lib.mkAfter ''
      mapfile -t brewPrune < <(
        { printf '%s\n' "$brewInstalled"; /usr/bin/sudo -u ${user} -H ${cfg.prefix}/bin/brew info --json=v2 --installed; } \
          | ${lib.getExe pkgs.jq} -rs --args '[.[] | (.formulae[] | [.tap // empty, .name]), (.casks[] | select(.version != "latest" or (IN(.full_token; $ARGS.positional[]) | not)) | [.tap // empty, .token]) | join("/")] | unique[]' ${lib.escapeShellArgs greedyCasks}
      )
      if [ "''${#brewPrune[@]}" -gt 0 ]; then
        /usr/bin/sudo -u ${user} -H ${cfg.prefix}/bin/brew cleanup --prune=all "''${brewPrune[@]}"
      fi
    '')
  ];

  # --- [STALE_APP_RESTART]
  # A running app whose code hash differs from its bundle on disk was replaced underneath
  # itself; macOS then refuses its TCC and notification grants until it relaunches.
  # Homebrew replaces the app of each greedy row and of each cask without auto_updates.
  system.activationScripts.postActivation.text = ''
    uid=$(/usr/bin/id -u ${user})
    /usr/bin/sudo -u ${user} -H ${cfg.prefix}/bin/brew info --cask --json=v2 ${lib.escapeShellArgs (map (cask: cask.name) cfg.casks)} \
      | ${lib.getExe pkgs.jq} -r --args '.casks[] | select(.auto_updates != true or IN(.full_token; $ARGS.positional[])) | .artifacts[] | .app? // empty | .[1].target? // (.[0] | split("/") | last) | strings' ${lib.escapeShellArgs greedyCasks} \
      | while IFS= read -r app; do
      bundle="/Applications/$app"
      exe=$(/usr/bin/plutil -extract CFBundleExecutable raw "$bundle/Contents/Info.plist" 2>/dev/null) || continue
      pids=$(/bin/ps -axo pid=,comm= | /usr/bin/awk -v executable="$bundle/Contents/MacOS/$exe" '{pid = $1; sub(/^[[:space:]]*[0-9]+[[:space:]]+/, ""); if ($0 == executable) print pid}')
      [ -n "$pids" ] || continue
      count=$(printf '%s\n' "$pids" | /usr/bin/wc -l | /usr/bin/tr -d ' ')
      if [ "$count" -gt 1 ]; then
        echo "skipping $app: $count processes" >&2
        continue
      fi
      pid=$pids
      running=$(/usr/bin/codesign -dvvv "$pid" 2>&1 | /usr/bin/grep '^CDHash=') || true
      disk=$(/usr/bin/codesign -dvvv "$bundle" 2>&1 | /usr/bin/grep '^CDHash=') || true
      if [ -z "$running" ] || [ -z "$disk" ]; then
        echo "cannot read the code hash of $app" >&2
        continue
      fi
      [ "$running" = "$disk" ] && continue
      echo "restarting $app: running code no longer matches its bundle" >&2
      /bin/launchctl asuser "$uid" /usr/bin/sudo -u ${user} /usr/bin/nohup /bin/sh -c \
        '/usr/bin/osascript -e "quit app \"$1\"" || exit; while /bin/kill -0 "$2" 2>/dev/null; do /bin/sleep 0.5; done; /usr/bin/open "$1"' \
        sh "$bundle" "$pid" >/dev/null 2>&1 &
    done
  '';

  homebrew = {
    enable = mkDefault true;

    taps = [
      {
        name = tap;
        trusted = true;
      }
    ];

    # --- [ACTIVATION_BEHAVIOR]
    onActivation = {
      upgrade = true;
      cleanup = "zap";
      extraFlags = ["--quiet"];
    };
  };
}
