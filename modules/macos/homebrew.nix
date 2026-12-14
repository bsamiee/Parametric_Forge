{ siteOptions, ... }:
{
  flake.modules.darwin.base =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      inherit (config.home-manager.users.${config.local.user.username}) xdg;
      siteApps = config.local.site.applications;
      cfg = config.homebrew;

      # --- [LOCAL_TAP] ------------------------------------------------------------------

      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/${builtins.replaceStrings [ "/" ] [ "/homebrew-" ] tap}";

      # --- [CATALOG] --------------------------------------------------------------------

      localCasks = lib.mapAttrs' (file: _: lib.nameValuePair (lib.removeSuffix ".rb" file) file) (
        builtins.readDir ./Casks
      );
      caskApps = lib.filter (app: app.cask != null) (lib.attrValues siteApps);
      caskToken = app: app.cask.name or app.cask;
      caskEntry =
        app:
        lib.optionalAttrs (lib.isAttrs app.cask) app.cask
        // {
          name = lib.optionalString (localCasks ? ${caskToken app}) "${tap}/" + caskToken app;
        };
      casks = map caskEntry caskApps;
      greedyCasks = map (app: baseNameOf (caskToken app)) (lib.filter (app: app.greedy) caskApps);
      masApps =
        siteApps
        |> lib.filterAttrs (_: a: a.mas != null)
        |> lib.mapAttrs' (_: a: lib.nameValuePair a.mas.name a.mas.id);

      # --- [XCODE_LATEST] ---------------------------------------------------------------

      # xcodes --latest skips prereleases and --latest-prerelease skips releases, so Xcode Releases' own order picks the flag
      xcodeLatest = pkgs.writeShellApplication {
        name = "xcode-latest";
        runtimeInputs = [
          pkgs.jq
          pkgs.aria2
          pkgs.curl
          pkgs.local.xcodes
        ];
        text = ''
          flag=''${ curl -fsSL https://xcodereleases.com/data.json | jq -er '
            max_by(._versionOrder) | objects | .version.release | objects |
            first((select(has("release")) | "--latest"), "--latest-prerelease")
          '; }
          xcodes install "$flag" --experimental-unxip --empty-trash --select
          /usr/bin/xcodebuild -checkFirstLaunchStatus || sudo /usr/bin/xcodebuild -runFirstLaunch
          /usr/bin/xcrun metal --version >/dev/null 2>&1 || /usr/bin/xcodebuild -downloadComponent MetalToolchain
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS] --------------------------------------------------------------------

      options.local.homebrew.xcodeLatest = lib.mkOption {
        type = lib.types.package;
        readOnly = true;
        default = xcodeLatest;
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      config.environment.systemPackages = [ xcodeLatest ];

      # --- [HOMEBREW] -------------------------------------------------------------------

      config.homebrew = {
        enable = true;

        taps = [
          {
            name = tap;
            trusted = true;
          }
        ];

        inherit casks masApps;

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
            HOMEBREW_BUNDLE_USER_CACHE = "${xdg.cacheHome}/homebrew/bundler";
            HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY = 1;
            HOMEBREW_BAT = 1;
            HOMEBREW_UPDATE_TO_TAG = 1;
            HOMEBREW_NO_ANALYTICS = 1;
            HOMEBREW_NO_ENV_HINTS = 1;
            HOMEBREW_NO_UPDATE_REPORT_NEW = 1;
            HOMEBREW_NO_EMOJI = 1;
            HOMEBREW_NO_ASK = 1;
            HOMEBREW_NO_INSTALL_CLEANUP = 1;
            HOMEBREW_NO_UPGRADE_QUIT_CASKS = 1;
            HOMEBREW_AUTO_UPDATE_QUIET = 1;
            HOMEBREW_NO_PATH_SHADOW_CHECK = 1;
            HOMEBREW_CLEANUP_MAX_AGE_DAYS = 7;
            HOMEBREW_UPGRADE_GREEDY_CASKS = lib.concatStringsSep " " greedyCasks;
          };
        };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Stamp-gate Homebrew bundle on Brewfile hash + Caskroom/tap mtime; bypassed by --force (clears activation stamps) or --upgrade
      config.system.activationScripts.homebrew.text =
        let
          stampFile = "${xdg.stateHome}/activation/homebrew.stamp";
          brewfileHash = builtins.hashString "sha256" cfg.brewfile;
          watchPaths = lib.escapeShellArgs [
            "${cfg.prefix}/Caskroom"
            "/etc/${tapEtc}/Casks"
          ];
        in
        lib.mkForce ''
          [[ ${lib.escapeShellArg tapDir} -ef /etc/${tapEtc} ]] ||
            /usr/bin/sudo -u ${lib.escapeShellArg cfg.user} /bin/sh -c 'mkdir -p "''${1%/*}" && ln -sfh /etc/${tapEtc} "$1"' _ ${lib.escapeShellArg tapDir}
          _brew_watch() {
            local _p _out=""
            local -A _st=()
            for _p; do
              if stat -A _st "$_p" 2>/dev/null; then
                _out+="''${_st[device]}:''${_st[inode]}:''${_st[mtime]}"$'\n'
              fi
            done
            REPLY=$_out
          }
          _brew_stamp=${lib.escapeShellArg stampFile}
          _brew_sig="${brewfileHash}:''${| _brew_watch ${watchPaths}; }"
          if [[ -n ''${HOMEBREW_FORCE_BUNDLE-} || -n ''${REDEPLOY_UPGRADE-} || ! -f $_brew_stamp || $(<"$_brew_stamp") != "$_brew_sig" ]]; then
            # Homebrew Bundle
            echo >&2 "Homebrew bundle..."
            if [ -f "${cfg.prefix}/bin/brew" ]; then
              ${cfg.onActivation.brewBundleCmd { onlyCheck = false; }}
              _brew_sig="${brewfileHash}:''${| _brew_watch ${watchPaths}; }"
              [[ -v DRY_RUN ]] || /usr/bin/sudo -u ${lib.escapeShellArg cfg.user} /bin/sh -c 'mkdir -p "''${1%/*}" && printf %s "$2" >"$1"' _ "$_brew_stamp" "$_brew_sig"
            else
              echo -e "\e[1;31merror: Homebrew is not installed, skipping...\e[0m" >&2
            fi
          fi
        '';
    };

  # Keep homebrew.stamp in the activation stamp directory across Home Manager's pruneActivationStamps pass
  flake.modules.homeManager.darwin.local.activationStamps.homebrew = { };
}
