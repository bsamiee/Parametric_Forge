{ config, ... }:
let
  inherit (config.local.manifest) pins;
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
      home = config.home-manager.users.${config.local.user.username};
      inherit (home) xdg;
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
      templates = lib.filterAttrs (_: lib.hasSuffix ".in") localCasks;
      templateCask =
        token: file:
        let
          pin = pins.${{ "t3-code-nightly" = "t3code"; }.${key} or key};
          key = lib.replaceStrings [ "@" ] [ "-" ] token;
          inherit (pin) version;
          inherit (pin.assets.${system + "-app"} or pin.assets.${system} or pin) url hash;
          inherit (pkgs.stdenv.hostPlatform) system;
          sha256 = builtins.convertHash {
            inherit hash;
            toHashFormat = "base16";
          };
        in
        ''
          substitute ${./Casks}/${file} "$out/${token}.rb" \
            --replace-fail @version@ ${lib.escapeShellArg version} \
            --replace-fail @sha256@ ${sha256} --replace-fail @url@ file://${
              pkgs.fetchurl { inherit url hash; }
            }
        '';
      tapCasks = pkgs.runCommandLocal "homebrew-casks" { } ''
        mkdir "$out"
        cp ${./Casks}/*.rb "$out/"
        ${lib.concatMapAttrsStringSep "" templateCask templates}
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
      pinned = lib.intersectLists (map (entry: entry.name) casks) (
        map (token: "${tap}/${token}") (lib.attrNames templates)
      );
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
        HOMEBREW_CACHE = "${xdg.cacheHome}/homebrew";
        HOMEBREW_SYSTEM_ENV_TAKES_PRIORITY = 1;
        HOMEBREW_BAT = 1;
        HOMEBREW_UPDATE_TO_TAG = 1;
        HOMEBREW_NO_ANALYTICS = 1;
        HOMEBREW_NO_ENV_HINTS = 1;
        HOMEBREW_NO_UPDATE_REPORT_NEW = 1;
        HOMEBREW_NO_EMOJI = 1;
        HOMEBREW_NO_ASK = 1;
        HOMEBREW_AUTO_UPDATE_QUIET = 1;
        HOMEBREW_NO_PATH_SHADOW_CHECK = 1;
        HOMEBREW_CLEANUP_MAX_AGE_DAYS = 7;
        HOMEBREW_UPGRADE_GREEDY_CASKS = lib.concatStringsSep " " greedyCasks;
      };
    in
    {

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

      config.system.activationScripts.homebrew.text =
        let
          bundle = cfg.onActivation.brewBundleCmd { onlyCheck = false; };
          install = lib.concatStringsSep " && " (
            [ bundle ]
            ++ lib.optionals (pinned != [ ]) (
              map
                (
                  command:
                  "${asUser} -H env HOMEBREW_NO_AUTO_UPDATE=1 ${cfg.prefix}/bin/brew ${command} ${lib.escapeShellArgs pinned}"
                )
                [
                  "upgrade --cask"
                  "cleanup --prune=all"
                ]
            )
          );
          key = builtins.hashString "sha256" "${install}${tapCasks}${brewEnv}";
          stampFile = "${home.local.activationStampDir}/system/homebrew.stamp";
          stamp = lib.escapeShellArg stampFile;
          asUser = "/usr/bin/sudo -u ${lib.escapeShellArg cfg.user}";
        in
        lib.mkForce ''
          [[ ${lib.escapeShellArg tapDir} -ef /etc/${tapEtc} ]] || {
            ${asUser} /bin/mkdir -p ${lib.escapeShellArg (dirOf tapDir)} &&
              ${asUser} /bin/ln -sfh /etc/${tapEtc} ${lib.escapeShellArg tapDir}
          }
          ! ${home.local.activationForced} &&
          [[ -f ${stamp} && $(<${stamp}) == ${key}${
            lib.concatMapStrings (dir: " && ! ${cfg.prefix}/${dir} -nt ${stamp}") [
              "Caskroom"
              "Cellar"
            ]
            + lib.concatMapStrings (name: " && -d /Applications/${lib.escapeShellArg name}.app") (
              lib.attrNames masApps
            )
          } ]] || {
            echo >&2 "Homebrew bundle..."
            if ${install}; then
              ${asUser} /bin/mkdir -p ${lib.escapeShellArg (dirOf stampFile)} &&
                printf %s ${key} | ${asUser} /usr/bin/tee ${stamp} >/dev/null
            else
              code=$?
              trap 'printf "\e[1;31merror: Homebrew bundle exited %d; the next activation reruns it\e[0m\n" "$code" >&2; exit 1' EXIT
            fi
          }
        '';
    };
}
