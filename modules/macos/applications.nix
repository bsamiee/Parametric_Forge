{
  config,
  lib,
  siteOptions,
  ...
}:
let

  # --- [APPLICATION_SCHEMA] -------------------------------------------------------------

  handlerFields = [
    "utis"
    "extensions"
    "schemes"
  ];
  handlerOptions = lib.genAttrs handlerFields (
    _:
    lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ ];
    }
  );
  applicationOption = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = handlerOptions // {
          id = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
          path = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
          copyApp = lib.mkOption {
            type = lib.types.nullOr lib.types.str;
            default = null;
          };
          cask = lib.mkOption {
            type = lib.types.nullOr (lib.types.either lib.types.str lib.types.attrs);
            default = null;
          };
          localCask = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
          greedy = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
          mas = lib.mkOption {
            type = lib.types.nullOr (
              lib.types.submodule {
                options = {
                  name = lib.mkOption { type = lib.types.str; };
                  id = lib.mkOption { type = lib.types.ints.positive; };
                };
              }
            );
            default = null;
          };
          # Relative paths resolve under bundle path; leading "/" stays verbatim
          appBins = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
          };
          sparkle = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
          preventSleep = lib.mkOption {
            type = lib.types.bool;
            default = false;
          };
          defaults = lib.mkOption {
            type = lib.types.attrsOf lib.types.anything;
            default = { };
          };
          spotlightExclude = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
        };
      }
    );
    default = { };
  };

  # --- [APPLICATION_DEFAULTS] -----------------------------------------------------------

  fields = lib.mapAttrs (_: lib.mkDefault);
  applicationDefaults = lib.mapAttrs (
    _: app:
    fields app
    // {
      appBins = fields app.appBins;
      defaults = fields app.defaults;
    }
    // lib.optionalAttrs (app.mas != null) { mas = fields app.mas; }
  ) config.local.applications;
in
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.applications = applicationOption;

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit applicationDefaults applicationOption; };

  # --- [HOME_MANAGER] -------------------------------------------------------------------

  config.flake.modules.homeManager.darwin =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      siteApps = config.local.site.applications;
      home = config.home.homeDirectory;
      launchServices = "${home}/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist";
      copyAppsRoot = "${home}/${config.targets.darwin.copyApps.directory}";
      hmApps = config.local.applications;
      rows = lib.attrValues hmApps;
      copiedApps =
        rows |> lib.filter (r: lib.hasPrefix "${copyAppsRoot}/" (toString r.path)) |> map (r: r.path);

      # --- [HANDLERS]

      plist = pkgs.formats.plist { };
      typeHandlers =
        rows
        |> lib.concatMap (
          r:
          map (uti: lib.nameValuePair uti r.id) r.utis
          ++ map (ext: lib.nameValuePair "extension:${ext}" r.id) r.extensions
        )
        |> lib.listToAttrs;
      urlHandlers =
        rows |> lib.concatMap (r: map (scheme: lib.nameValuePair scheme r.id) r.schemes) |> lib.listToAttrs;
      handlers = lib.filterAttrs (_: row: lib.any (field: row.${field} != [ ]) handlerFields) hmApps;

      # --- [BUNDLED_CLI]

      bundledCli =
        pkgs.runCommandLocal "bundled-cli"
          {
            __structuredAttrs = true;
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            bins = lib.concatMapAttrs (_: app: app.bins) hmApps;
          }
          ''
            mkdir -p "$out/bin"
            # Wrapped CLIs live in app installs outside the store, absent from the build sandbox
            assertExecutable() { :; }
            for name in "''${!bins[@]}"; do
              makeBinaryWrapper "''${bins[$name]}" "$out/bin/$name"
            done
          '';

      # --- [DEFAULT_APPLICATIONS]

      defaultApplications = pkgs.writeShellApplication {
        name = "default-applications";
        runtimeInputs = [ pkgs.local.utiluti ];
        text = ''
          mode=''${1-}
          [[ $mode != --file-types ]] || shift

          apply_handlers() {
            local registered report
            local -a args=()
            [[ -z $2 ]] || args+=(--type-file "$2")
            [[ $mode == --file-types || -z $3 ]] || args+=(--url-file "$3")
            (( ''${#args[@]} )) || return 0
            registered=''${ utiluti app for-id "$1"; } || return
            [[ -d "''${registered%%$'\n'*}" ]] || { printf 'Skipping unregistered app %s\n' "$1" >&2; return 0; }
            # utiluti manage reports row failures in its output and exits successfully.
            report=''${ utiluti manage "''${args[@]}"; } &&
              [[ $report != ERROR:* && $report != *$'\n'ERROR:* ]] && return 0
            printf 'Could not apply handlers for %s\n%s\n' "$1" "$report" >&2
            return 1
          }

          (( $# )) || set -- ${lib.escapeShellArgs (lib.attrNames handlers)}
          status=0
          for app; do
            case "$app" in
              ${lib.concatMapAttrsStringSep "\n" (
                name: row:
                let
                  file =
                    kind: entries:
                    let
                      owned = lib.filterAttrs (_: id: id == row.id) entries;
                    in
                    lib.escapeShellArg (
                      lib.optionalString (owned != { }) (toString (plist.generate "default-${name}-${kind}.plist" owned))
                    );
                in
                "${lib.escapeShellArg name}) apply_handlers ${lib.escapeShellArg row.id} ${file "types" typeHandlers} ${file "urls" urlHandlers} || status=1 ;;"
              ) handlers}
              *) printf 'Unknown handler app: %s\n' "$app" >&2; exit 64 ;;
            esac
          done
          exit "$status"
        '';
      };
    in
    {
      imports = [ siteOptions ];

      # --- [OPTIONS]

      options.local = {
        applications = lib.mkOption {
          type = lib.types.attrsOf (
            lib.types.submodule {
              options = handlerOptions // {
                id = lib.mkOption { type = lib.types.str; };
                path = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                bins = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                };
              };
            }
          );
          default = { };
        };
        applicationDefaults = lib.mkOption {
          type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
          default = { };
        };
        copyAppsRoot = lib.mkOption {
          type = lib.types.str;
          readOnly = true;
          default = copyAppsRoot;
        };
        copyAppPackages = lib.mkOption {
          type = lib.types.listOf lib.types.package;
          default = [ ];
        };
      };

      # --- [CATALOG]

      config.local.applications =
        siteApps
        |> lib.filterAttrs (_: a: a.id != null)
        |> lib.mapAttrs (
          _: a:
          let
            p = if a.copyApp != null then "${copyAppsRoot}/${a.copyApp}" else a.path;
          in
          lib.getAttrs ([ "id" ] ++ handlerFields) a
          // {
            path = p;
            bins = lib.mapAttrs (_: rel: if lib.hasPrefix "/" rel then rel else "${p}/${rel}") a.appBins;
          }
        );

      # --- [PACKAGES]

      config.home.packages = [
        bundledCli
        defaultApplications
      ];

      # --- [DEFAULTS]

      config.targets.darwin.copyApps.enable = false;
      config.local.applicationDefaults = lib.concatMapAttrs (
        _: app:
        let
          defaults =
            lib.optionalAttrs app.sparkle {
              SUEnableAutomaticChecks = true;
              SUAutomaticallyUpdate = true;
            }
            // lib.optionalAttrs app.preventSleep { NSAppSleepDisabled = true; }
            // app.defaults;
        in
        lib.optionalAttrs (app.id != null && defaults != { }) { ${app.id} = defaults; }
      ) siteApps;

      # --- [ACTIVATION]

      config.local.activationStamps = {
        copyApps = lib.mkIf (config.local.copyAppPackages != [ ]) {
          paths = [ (lib.escapeShellArg copyAppsRoot) ];
        };
      };
      config.home.activation = {
        copyApps =
          let
            appsEnv = pkgs.buildEnv {
              name = "home-manager-copy-apps";
              paths = config.local.copyAppPackages;
              pathsToLink = [ "/Applications" ];
            };
          in
          lib.mkIf (config.local.copyAppPackages != [ ]) (
            lib.hm.dag.entryAfter [ "linkGeneration" ] ''
              target=${lib.escapeShellArg copyAppsRoot}
              [[ ! -L $target ]] || { printf 'Refusing to copy apps through a symbolic directory: %s\n' "$target" >&2; exit 1; }
              [[ -d $target ]] || run /bin/mkdir -p "$target"
              run ${lib.getExe pkgs.rsync} --recursive --checksum --perms --links --copy-unsafe-links --specials --delete --chmod=+w ${appsEnv}/Applications/ "$target"
              ${lib.concatMapStringsSep "\n" (path: ''
                [[ ! -d ${lib.escapeShellArg path} ]] || run /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArg path}
              '') copiedApps}
            ''
          );
        setDefaultApplications = lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ] ''
          # Existing profiles retain their Launch Services selections.
          # Scheme changes can require an interactive system consent dialog.
          [[ -v oldGenPath || -e ${lib.escapeShellArg launchServices} ]] || run ${lib.getExe defaultApplications} --file-types
        '';
      };
    };
}
