{
  config,
  host,
  lib,
  toolchainEnv,
  ...
}:
let
  cfg = config.homebrew;
  brewfile = "homebrew/Brewfile";
  user = config.system.primaryUser;
  tap = "local/casks";
  tapEtc = "homebrew/tap";
  tapDir = "${cfg.prefix}/Library/Taps/local/homebrew-casks";
  legacyTapDir = "${cfg.prefix}/Library/Taps/bsamiee/homebrew-parametric-forge";
  asUser = "/usr/bin/sudo -u ${lib.escapeShellArg user} -H";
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
  environment = {
    etc = {
      ${brewfile}.text = cfg.brewfile;
      "${tapEtc}/Casks".source = ./Casks;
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
        HOMEBREW_CLEANUP_MAX_AGE_DAYS=7
        HOMEBREW_NO_UPGRADE_AUTO_UPDATES_CASKS=1
        HOMEBREW_UPGRADE_GREEDY_CASKS=${lib.concatStringsSep " " greedyCasks}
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

  # --- [LOCAL_TAP_MOUNT]
  system.activationScripts.homebrew.text = lib.mkBefore ''
    tapDir=${lib.escapeShellArg tapDir}
    [[ -L $tapDir && ''${ /usr/bin/readlink "$tapDir"; } == /etc/${tapEtc} ]] || {
      /bin/rm -rf "$tapDir"
      ${asUser} /bin/mkdir -p "''${tapDir%/*}"
      ${asUser} /bin/ln -s /etc/${tapEtc} "$tapDir"
    }
    legacyTapDir=${lib.escapeShellArg legacyTapDir}
    [[ ! -L $legacyTapDir && ! -e $legacyTapDir ]] || {
      /bin/rm -rf "$legacyTapDir"
      /bin/rmdir "''${legacyTapDir%/*}" 2>/dev/null || true
    }
  '';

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
      "font-markazi-text"
      "font-reem-kufi"
      "font-qahiri"

      # --- [3D_CREATION]
      (greedy "local/casks/blender@daily")
      "epic-games"
      "local/casks/f3d-app"
      "inkscape"

      # --- [3D_PRINTING]
      "bambu-studio"
      (greedy "orcaslicer@nightly")

      # --- [MOTION_AND_REVIEW]
      "local/casks/mrv2"

      # --- [VIRTUALIZATION]
      "parallels"

      # --- [UTILITIES_SYSTEM_ENHANCEMENT]
      "karabiner-elements"
    ];

    # --- [ACTIVATION_BEHAVIOR]
    onActivation = {
      upgrade = false;
      cleanup = "uninstall";
      extraFlags = [ "--quiet" ];
    };
  };
}
