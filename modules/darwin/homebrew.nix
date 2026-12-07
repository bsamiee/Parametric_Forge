{ config, ... }:
let
  inherit (config.local.lib) launchdJob mkStampGate;
in
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      ...
    }:
    let
      inherit (config.local) host user;
      inherit (config.local.env) xdg;
      cfg = config.homebrew;
      brewfile = "homebrew/Brewfile";
      brewfileHash = builtins.hashString "sha256" cfg.brewfile;
      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/local/homebrew-casks";
      asUser = "/usr/bin/sudo -u ${lib.escapeShellArg user.username} -H";
      brewStatPaths =
        lib.escapeShellArgs [
          "${cfg.prefix}/bin/brew"
          "${cfg.prefix}/Caskroom"
          "${cfg.prefix}/Cellar"
          "${cfg.prefix}/Library/Taps"
          "${xdg.configHome}/homebrew/trust.json"
        ]
        + " ${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*";
      greedy = name: {
        inherit name;
        greedy = true;
      };
      greedyCasks =
        cfg.casks
        |> lib.filter (cask: cask.greedy == true)
        |> map (cask: cask.name |> lib.splitString "/" |> lib.last);
    in
    {
      # --- [ENVIRONMENT]
      environment.etc = {
        ${brewfile}.text = cfg.brewfile;
        "${tapEtc}/Casks".source = ./Casks;
        "homebrew/brew.env".text = lib.generators.toKeyValue { } {
          HOMEBREW_BUNDLE_FILE = "/etc/${brewfile}";
          HOMEBREW_XDG_CONFIG_HOME = xdg.configHome;
          HOMEBREW_BUNDLE_USER_CACHE = "${xdg.cacheHome}/homebrew/bundler";
          HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY = 1;
          HOMEBREW_BAT = 1;
          HOMEBREW_NO_AUTO_UPDATE = 1;
          HOMEBREW_UPDATE_TO_TAG = 1;
          HOMEBREW_NO_ANALYTICS = 1;
          HOMEBREW_NO_ENV_HINTS = 1;
          HOMEBREW_NO_UPDATE_REPORT_NEW = 1;
          HOMEBREW_NO_EMOJI = 1;
          HOMEBREW_NO_ASK = 1;
          HOMEBREW_CLEANUP_MAX_AGE_DAYS = 7;
          HOMEBREW_UPGRADE_GREEDY_CASKS = lib.concatStringsSep " " greedyCasks;
        };
      };

      # --- [CATALOG_UPDATE]
      launchd.user.agents.brew-update.serviceConfig = launchdJob {
        name = "brew-update";
        argv = [
          "${cfg.prefix}/bin/brew"
          "update"
          "--quiet"
        ];
        logDir = "${host.homeDir}/Library/Logs";
        lowPriority = true;
        extra.StartInterval = 3600;
      };

      # --- [LOCAL_TAP_MOUNT_AND_BUNDLE]
      system.activationScripts.homebrew.text = lib.mkMerge [
        (lib.mkOrder 400 ''
          tapDir=${lib.escapeShellArg tapDir}
          [[ -L $tapDir && ''${ /usr/bin/readlink "$tapDir"; } == /etc/${tapEtc} ]] || {
            /bin/rm -rf "$tapDir"
            ${asUser} /bin/mkdir -p "''${tapDir%/*}"
            ${asUser} /bin/ln -s /etc/${tapEtc} "$tapDir"
          }
        '')
        (mkStampGate {
          name = "homebrew";
          sigExpr = ''"${brewfileHash}:${./Casks}:''${ _s=''${ /usr/bin/stat -f '%N:%m:%i' ${brewStatPaths} 2>/dev/null || true; }; printf '%s' "''${_s//$'\n'/|}"; }"'';
        })
      ];

      homebrew = {
        enable = true;

        taps = [
          {
            name = tap;
            trusted = true;
          }
        ];

        casks = [
          # --- [SYSTEM_CORE_TOOLS]
          "1password@nightly"
          "cleanshot"
          (greedy "wezterm@nightly")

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
          "antigravity"
          "chatgpt"
          "claude"
          "visual-studio-code"

          # --- [MEDIA_ENTERTAINMENT]
          "local/casks/voicebox"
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
          "font-sf-pro"
          "font-sf-arabic"

          # --- [3D_CREATION]
          (greedy "local/casks/blender@daily")
          "epic-games"
          "local/casks/f3d-app"
          "inkscape"

          # --- [3D_PRINTING]
          "bambu-studio@beta"
          (greedy "orcaslicer@nightly")

          # --- [MOTION_AND_REVIEW]
          "local/casks/mrv2"

          # --- [VIRTUALIZATION]
          "parallels"

          # --- [UTILITIES_SYSTEM_ENHANCEMENT]
          (greedy "karabiner-elements")
          "linearmouse@beta"
        ];

        # --- [ACTIVATION_BEHAVIOR]
        onActivation = {
          cleanup = "uninstall";
          extraFlags = [ "--quiet" ];
        };
      };
    };
}
