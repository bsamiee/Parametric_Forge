{ siteOptions, ... }:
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
      inherit (config.local.host) xdg;
      siteApps = config.local.site.applications;
      cfg = config.homebrew;
      brew = config.local.homebrew;

      # --- [LOCAL_TAP] ------------------------------------------------------------------

      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/${builtins.replaceStrings [ "/" ] [ "/homebrew-" ] tap}";
      asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user} -H";

      # --- [CATALOG] --------------------------------------------------------------------

      caskApps = lib.filterAttrs (_: a: a.cask != null) siteApps;
      caskToken = a: if lib.isString a.cask then a.cask else a.cask.name;
      caskEntry =
        a:
        let
          rawName = caskToken a;
          name = if a.localCask then "${tap}/${rawName}" else rawName;
        in
        if lib.isAttrs a.cask then a.cask // { inherit name; } else name;
      casks = lib.mapAttrsToList (_: caskEntry) caskApps;
      greedyCasks =
        caskApps |> lib.filterAttrs (_: a: a.greedy) |> lib.mapAttrsToList (_: a: baseNameOf (caskToken a));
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
          flag=''${ curl -fsSL https://xcodereleases.com/data.json | jq -r 'max_by(._versionOrder).version.release | if has("release") then "--latest" else "--latest-prerelease" end'; }
          xcodes install "$flag" --experimental-unxip --empty-trash --select
          /usr/bin/xcodebuild -checkFirstLaunchStatus || sudo /usr/bin/xcodebuild -runFirstLaunch
          /usr/bin/xcrun metal --version >/dev/null 2>&1 || /usr/bin/xcodebuild -downloadComponent MetalToolchain
        '';
      };
    in
    {
      imports = [ siteOptions ];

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
        xcodeLatest = lib.mkOption {
          type = lib.types.package;
          readOnly = true;
          default = xcodeLatest;
        };
      };

      # --- [PACKAGES] -------------------------------------------------------------------

      # Homebrew Bundle installs its own mas when none is on PATH
      config.environment.systemPackages = [
        pkgs.mas
        xcodeLatest
      ];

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
            HOMEBREW_XDG_CONFIG_HOME = xdg.configHome;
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
          paths =
            map lib.escapeShellArg [
              brew.bin
              "/Applications"
              "/Library/Receipts/InstallHistory.plist"
              "${cfg.prefix}/Caskroom"
              "${cfg.prefix}/Cellar"
              "${cfg.prefix}/Library/Taps"
              "${xdg.configHome}/homebrew/trust.json"
            ]
            ++ [ "${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*" ];
        })
      ];
    };
}
