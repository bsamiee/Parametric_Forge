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

      # --- [LOCAL_TAP] ------------------------------------------------------------------

      tap = "local/casks";
      tapEtc = "homebrew/tap";
      tapDir = "${cfg.prefix}/Library/Taps/${builtins.replaceStrings [ "/" ] [ "/homebrew-" ] tap}";
      asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user} -H";

      # --- [CATALOG] --------------------------------------------------------------------

      caskApps = lib.filter (app: app.cask != null) (lib.attrValues siteApps);
      caskToken = app: app.cask.name or app.cask;
      caskEntry =
        app:
        lib.optionalAttrs (lib.isAttrs app.cask) app.cask
        // {
          name = lib.optionalString app.localCask "${tap}/" + caskToken app;
        };
      casks = map caskEntry caskApps;
      greedyCasks = map (app: baseNameOf (caskToken app)) (lib.filter (app: app.greedy) caskApps);
      extraCaskPaths =
        caskApps
        |> builtins.catAttrs "path"
        |> lib.filter (path: path != null && !lib.hasPrefix "/Applications/" path);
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
            if has("release") then "--latest" else "--latest-prerelease" end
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

      options.local.homebrew = {
        bin = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = "${cfg.prefix}/bin/brew";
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
            HOMEBREW_CLEANUP_MAX_AGE_DAYS = 7;
            HOMEBREW_UPGRADE_GREEDY_CASKS = lib.concatStringsSep " " greedyCasks;
          };
        };

      # --- [ACTIVATION] -----------------------------------------------------------------

      config.system.activationScripts.homebrew.text = lib.mkIf cfg.enable (
        lib.mkMerge [
          (lib.mkOrder 400 ''
            tapDir=${lib.escapeShellArg tapDir}
            if [[ -f ${lib.escapeShellArg config.local.homebrew.bin} ]] &&
               [[ ! -L $tapDir || ''${ /usr/bin/readlink "$tapDir"; } != /etc/${tapEtc} ]]; then
              if [[ -e $tapDir || -L $tapDir ]]; then
                printf 'Refusing to replace unmanaged Homebrew tap: %s\n' "$tapDir" >&2
                exit 1
              fi
              [[ -d ''${tapDir%/*} ]] || ${asUser} /bin/mkdir -p "''${tapDir%/*}"
              ${asUser} ${lib.getExe' pkgs.coreutils "ln"} -sT /etc/${tapEtc} "$tapDir"
            fi
          '')
          (mkStampGate {
            name = "homebrew";
            key = cfg.onActivation.brewBundleCmd { onlyCheck = false; };
            paths =
              map lib.escapeShellArg (
                [
                  config.local.homebrew.bin
                  "/etc/homebrew/brew.env"
                  "${tapDir}/Casks"
                  "/Applications"
                  "/Library/Receipts/InstallHistory.plist"
                  "${cfg.prefix}/Caskroom"
                  "${cfg.prefix}/Cellar"
                  "${cfg.prefix}/Library/Taps"
                  "${xdg.configHome}/homebrew/trust.json"
                ]
                ++ extraCaskPaths
              )
              ++ [ "${lib.escapeShellArg "${cfg.prefix}/Library/Taps"}/*" ];
          })
        ]
      );
    };
}
