{ config, ... }:
let
  inherit (config.local.lib) darwinJob;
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
      cfg = config.homebrew;
      brewfile = "homebrew/Brewfile";
      brewfileHash = builtins.hashString "sha256" cfg.brewfile;
      user = config.system.primaryUser;
      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/local/homebrew-casks";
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
      environment.etc = {
        ${brewfile}.text = cfg.brewfile;
        "${tapEtc}/Casks".source = ./Casks;
        "homebrew/brew.env".text = lib.generators.toKeyValue { } {
          HOMEBREW_BUNDLE_FILE = "/etc/${brewfile}";
          HOMEBREW_XDG_CONFIG_HOME = config.local.env.sharedEnv.XDG_CONFIG_HOME;
          HOMEBREW_BUNDLE_USER_CACHE = "${config.local.env.sharedEnv.XDG_CACHE_HOME}/homebrew/bundler";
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
      launchd.user.agents.brew-update = darwinJob {
        name = "brew-update";
        argv = [
          "${cfg.prefix}/bin/brew"
          "update"
          "--quiet"
        ];
        logDir = "${host.homeDir}/Library/Logs";
        extra.StartInterval = 3600;
      };

      # --- [LOCAL_TAP_MOUNT_AND_BUNDLE]
      system.activationScripts.homebrew.text = lib.mkForce ''
        tapDir=${lib.escapeShellArg tapDir}
        [[ -L $tapDir && ''${ /usr/bin/readlink "$tapDir"; } == /etc/${tapEtc} ]] || {
          /bin/rm -rf "$tapDir"
          ${asUser} /bin/mkdir -p "''${tapDir%/*}"
          ${asUser} /bin/ln -s /etc/${tapEtc} "$tapDir"
        }

        _brew_sig() {
          local -a _paths=(
            ${lib.escapeShellArg "${cfg.prefix}/Caskroom"}
            ${lib.escapeShellArg "${cfg.prefix}/Cellar"}
            ${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}
            ${lib.escapeShellArg "${config.local.env.sharedEnv.XDG_CONFIG_HOME}/homebrew/trust.json"}
          )
          local _tap _stat
          for _tap in ${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*; do
            if [[ -e $_tap || -L $_tap ]]; then
              _paths+=("$_tap")
            fi
          done
          _stat=''${ /usr/bin/stat -f '%N:%m:%i' "''${_paths[@]}" 2>/dev/null || true; }
          printf '%s\n' ${lib.escapeShellArg "${brewfileHash}:${./Casks}:"}"''${_stat//$'\n'/|}"
        }

        _brew_stamp=/var/db/nix-darwin-homebrew.stamp
        if [[ -f ${lib.escapeShellArg "${cfg.prefix}/bin/brew"} ]]; then
          _brew_cur=''${ _brew_sig; }
          _brew_prev=""
          if [[ -f $_brew_stamp ]]; then
            IFS= read -r _brew_prev <"$_brew_stamp" || true
          fi
          if [[ $_brew_prev != "$_brew_cur" ]]; then
            echo >&2 "Homebrew bundle..."
            ${cfg.onActivation.brewBundleCmd { onlyCheck = false; }}
            printf '%s\n' "''${ _brew_sig; }" >"$_brew_stamp"
          fi
        else
          echo -e "\e[1;31merror: Homebrew is not installed, skipping...\e[0m" >&2
        fi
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
