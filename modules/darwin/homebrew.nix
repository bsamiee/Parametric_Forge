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
      inherit (config.local) host;
      inherit (config.local.env) xdg;
      cfg = config.homebrew;
      brewfile = "homebrew/Brewfile";
      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/${builtins.replaceStrings [ "/" ] [ "/homebrew-" ] tap}";
      asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user} -H";
      localCasks =
        builtins.readDir ./Casks |> lib.attrNames |> map (file: "${tap}/${lib.removeSuffix ".rb" file}");
      greedyCasks = [
        "wezterm@nightly"
        "blender@daily"
        "orcaslicer@nightly"
        "karabiner-elements"
      ];
    in
    {

      # --- [ENVIRONMENT] ----------------------------------------------------------------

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

      # --- [CATALOG_UPDATE] -------------------------------------------------------------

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

      # --- [LOCAL_TAP_AND_BUNDLE] -------------------------------------------------------

      system.activationScripts.homebrew.text = lib.mkMerge [
        (lib.mkOrder 400 ''
          tapDir=${lib.escapeShellArg tapDir}
          [[ ''${ /usr/bin/readlink "$tapDir"; } == /etc/${tapEtc} ]] || {
            /bin/rm -rf "$tapDir"
            ${asUser} /bin/mkdir -p "''${tapDir%/*}"
            ${asUser} /bin/ln -s /etc/${tapEtc} "$tapDir"
          }
        '')
        (mkStampGate {
          name = "homebrew";
          hash = builtins.hashString "sha256" (cfg.onActivation.brewBundleCmd { onlyCheck = false; });
          paths =
            map lib.escapeShellArg [
              "${cfg.prefix}/bin/brew"
              "${cfg.prefix}/Caskroom"
              "${cfg.prefix}/Cellar"
              "${cfg.prefix}/Library/Taps"
              "${xdg.configHome}/homebrew/trust.json"
            ]
            ++ [ "${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*" ];
        })
      ];

      # --- [PACKAGES] -------------------------------------------------------------------

      homebrew = {
        enable = true;

        taps = [
          {
            name = tap;
            trusted = true;
          }
        ];

        casks =
          [

            # --- [SYSTEM_CORE_TOOLS]

            "1password@nightly"
            "cleanshot"
            "wezterm@nightly"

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

            "epic-games"
            "inkscape"

            # --- [3D_PRINTING]

            "bambu-studio@beta"
            "orcaslicer@nightly"

            # --- [VIRTUALIZATION]

            "parallels"

            # --- [UTILITIES_SYSTEM_ENHANCEMENT]

            "karabiner-elements"
            "linearmouse@beta"
          ]
          ++ localCasks
          |> map (
            name:
            if lib.elem (baseNameOf name) greedyCasks then
              {
                inherit name;
                greedy = true;
              }
            else
              name
          );

        masApps = {
          Developer = 640199958;
          Drafts = 1435957248;
          "Microsoft Excel" = 462058435;
          "Microsoft Word" = 462054704;
          Xcode = 497799835;
        };

        onActivation = {
          cleanup = "uninstall";
          extraFlags = [ "--quiet" ];
        };
      };
    };
}
