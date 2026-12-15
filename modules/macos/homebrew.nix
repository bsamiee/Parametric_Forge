{ config, siteOptions, ... }:
let
  inherit (config.local.manifest.pins) rhino-mac;
in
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

      localCasks =
        builtins.readDir ./Casks
        |> lib.mapAttrs' (
          file: _: lib.nameValuePair (lib.removeSuffix ".rb" (lib.removeSuffix ".in" file)) file
        );
      # Share the signed desktop image with the native SDK's link stubs.
      tapCasks =
        pkgs.runCommandLocal "homebrew-casks"
          {
            inherit (rhino-mac) version url;
            sha256 = builtins.convertHash {
              inherit (rhino-mac) hash;
              toHashFormat = "base16";
            };
          }
          ''
            mkdir "$out"
            cp ${./Casks}/*.rb "$out/"
            substitute ${./Casks}/rhino@daily.rb.in "$out/rhino@daily.rb" --subst-var version --subst-var sha256 --subst-var url
          '';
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

      # --- [BREW_ENV] -------------------------------------------------------------------

      brewfile = "homebrew/Brewfile";
      brewEnv = lib.generators.toKeyValue { } {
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

      config.environment.etc = {
        ${brewfile}.text = cfg.brewfile;
        "${tapEtc}/Casks".source = tapCasks;
        "homebrew/brew.env".text = brewEnv;
      };

      # --- [ACTIVATION] -----------------------------------------------------------------

      # Bundle reruns when its command, local casks, or settings change, or when the Caskroom gains
      # or loses a cask after the last bundle wrote the stamp; redeploy --force clears the stamp.
      # nix-darwin's checks abort activation before this point when brew is missing. A failed bundle
      # leaves the stamp stale and fails activation only after Home Manager and /run/current-system land.
      config.system.activationScripts.homebrew.text =
        let
          bundle = cfg.onActivation.brewBundleCmd { onlyCheck = false; };
          key = builtins.hashString "sha256" "${bundle}${tapCasks}${brewEnv}";
          stamp = lib.escapeShellArg "${xdg.stateHome}/activation/homebrew.stamp";
          asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user}";
        in
        lib.mkForce ''
          [[ ${lib.escapeShellArg tapDir} -ef /etc/${tapEtc} ]] ||
            ${asUser} /bin/sh -c 'mkdir -p "''${1%/*}" && ln -sfh /etc/${tapEtc} "$1"' _ ${lib.escapeShellArg tapDir}
          [[ -f ${stamp} && $(<${stamp}) == ${key} && ! ${lib.escapeShellArg "${cfg.prefix}/Caskroom"} -nt ${stamp} ]] || {
            echo >&2 "Homebrew bundle..."
            if ${bundle}; then
              ${asUser} /bin/sh -c 'mkdir -p "''${1%/*}" && printf %s "$2" >"$1"' _ ${stamp} ${key}
            else
              code=$?
              trap 'printf "\e[1;31merror: Homebrew bundle exited %d; the next activation reruns it\e[0m\n" "$code" >&2; exit 1' EXIT
            fi
          }
        '';
    };

  # Keep homebrew.stamp in the activation stamp directory across Home Manager's pruneActivationStamps pass
  flake.modules.homeManager.darwin.local.activationStamps.homebrew = { };
}
