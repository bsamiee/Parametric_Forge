{ launchdJob, ... }:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      mkStampGate,
      ...
    }:
    let
      inherit (config.local) host;
      inherit (config.local.env) xdg;
      cfg = config.homebrew;
      brew = config.local.homebrew;

      # --- [LOCAL_TAP] ------------------------------------------------------------------

      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/${builtins.replaceStrings [ "/" ] [ "/homebrew-" ] tap}";
      asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user} -H";
      localCasks =
        builtins.readDir ./Casks |> lib.attrNames |> map (file: "${tap}/${lib.removeSuffix ".rb" file}");

      # --- [GREEDY_CASKS] ---------------------------------------------------------------

      greedyCasks = [
        "wezterm@nightly"
        "blender@daily"
        "orcaslicer@nightly"
        "karabiner-elements@beta"
      ];
    in
    {

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.homebrew = {
        bin = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${cfg.prefix}/bin/brew";
        };
        cleanupDays = lib.mkOption {
          type = lib.types.ints.positive;
          readOnly = true;
          default = 7;
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      # Homebrew Bundle installs its own mas when none is on PATH
      config.environment.systemPackages = [ pkgs.mas ];

      # --- [HOMEBREW] -------------------------------------------------------------------

      config.homebrew = {
        enable = true;

        taps = [
          {
            name = tap;
            trusted = true;
          }
        ];

        casks =
          [

            # --- [CORE_APPS]

            "1password@nightly"
            "cleanshot"
            "wezterm@nightly"

            # --- [UTILITIES]

            "airbuddy"
            "aldente"
            "raycast"

            # --- [BROWSERS]

            "google-chrome"
            "tor-browser@alpha"

            # --- [NETWORK]

            "tailscale-app"

            # --- [COMMUNICATION]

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
            "visual-studio-code@insiders"

            # --- [MEDIA]

            "spotify"

            # --- [DOCUMENTS]

            "calibre"
            "libreoffice"
            "microsoft-excel"
            "microsoft-word"

            # --- [QUICKLOOK_PLUGINS]

            "syntax-highlight"
            "qlmarkdown"
            "betterzip"
            "suspicious-package"

            # --- [FONTS]

            "font-sf-pro"
            "font-sf-arabic"

            # --- [GRAPHICS]

            "epic-games"
            "inkscape"

            # --- [3D_PRINTING]

            "bambu-studio@beta"
            "orcaslicer@nightly"

            # --- [VIRTUALIZATION]

            "parallels"

            # --- [INPUT_DEVICES]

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
          Xcode = 497799835;
        };

        onActivation = {
          cleanup = "uninstall";
          extraFlags = [ "--quiet" ];
        };
      };

      # --- [CONFIG_FILES] ---------------------------------------------------------------

      config.environment.etc =
        let
          brewfile = "homebrew/Brewfile";
        in
        {
          ${brewfile}.text = cfg.brewfile;
          "${tapEtc}/Casks".source = ./Casks;
          "homebrew/brew.env".text = lib.generators.toKeyValue { } {
            HOMEBREW_BUNDLE_FILE_GLOBAL = "/etc/${brewfile}";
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
            HOMEBREW_CLEANUP_MAX_AGE_DAYS = brew.cleanupDays;
            HOMEBREW_UPGRADE_GREEDY_CASKS = lib.concatStringsSep " " greedyCasks;
          };
        };

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.system.activationScripts.homebrew.text = lib.mkMerge [
        (lib.mkOrder 400 ''
          tapDir=${lib.escapeShellArg tapDir}
          if [[ ''${ /usr/bin/readlink "$tapDir"; } != /etc/${tapEtc} ]]; then
            if [[ -L "$tapDir" ]]; then
              ${asUser} /bin/rm -- "$tapDir"
            elif [[ -e "$tapDir" ]]; then
              printf 'Refusing to replace unmanaged Homebrew tap: %s\n' "$tapDir" >&2
              exit 1
            fi
            ${asUser} /bin/mkdir -p "''${tapDir%/*}"
            ${asUser} /bin/ln -s /etc/${tapEtc} "$tapDir"
          fi
        '')
        (mkStampGate {
          name = "homebrew";
          key = cfg.onActivation.brewBundleCmd { onlyCheck = false; };
          bypass = ''! PATH="${cfg.prefix}/bin:${lib.makeBinPath [ pkgs.mas ]}:$PATH" ${asUser} --preserve-env=PATH ${lib.escapeShellArg brew.bin} bundle check --file=/etc/homebrew/Brewfile --no-upgrade >/dev/null 2>&1'';
          paths =
            map lib.escapeShellArg [
              brew.bin
              "${cfg.prefix}/Caskroom"
              "${cfg.prefix}/Cellar"
              "${cfg.prefix}/Library/Taps"
              "${xdg.configHome}/homebrew/trust.json"
            ]
            ++ [ "${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*" ];
        })
      ];

      # --- [LAUNCHD] --------------------------------------------------------------------

      config.launchd.user.agents.brew-update.serviceConfig = launchdJob {
        name = "brew-update";
        argv = [
          brew.bin
          "update"
          "--quiet"
        ];
        inherit (host) logDir;
        lowPriority = true;
        extra.StartInterval = 3600;
      };
    };
}
