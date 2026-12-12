{ lib, siteOptions, ... }:
{

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.applications = lib.mkOption {
    type = lib.types.attrsOf (
      lib.types.submodule {
        options = {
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
          utis = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          extensions = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
          };
          schemes = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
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
          extraDefaults = lib.mkOption {
            type = lib.types.attrsOf (lib.types.attrsOf lib.types.anything);
            default = { };
          };
          # Home-relative file path so flake-level rows remain host-independent
          jsonPatch = lib.mkOption {
            type = lib.types.nullOr (
              lib.types.submodule {
                options = {
                  file = lib.mkOption { type = lib.types.str; };
                  exe = lib.mkOption {
                    type = lib.types.nullOr lib.types.str;
                    default = null;
                  };
                  path = lib.mkOption {
                    type = lib.types.listOf lib.types.str;
                    default = [ ];
                  };
                  indent = lib.mkOption {
                    type = lib.types.str;
                    default = "--indent 2";
                  };
                  create = lib.mkOption {
                    type = lib.types.bool;
                    default = false;
                  };
                  patch = lib.mkOption { type = lib.types.attrsOf lib.types.anything; };
                };
              }
            );
            default = null;
          };
          staticFiles = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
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
      copyAppsRoot = "${home}/${config.targets.darwin.copyApps.directory}";
      resolvedPath = a: if a.copyApp != null then "${copyAppsRoot}/${a.copyApp}" else a.path;
      resolveBin = p: rel: if lib.hasPrefix "/" rel then rel else "${p}/${rel}";
      hmApps = config.local.applications;
      rows = lib.attrValues hmApps;
      copiedApps =
        rows |> lib.filter (r: lib.hasPrefix "${copyAppsRoot}/" (toString r.path)) |> map (r: r.path);
      jsonPatchApps = lib.filterAttrs (_: a: a.jsonPatch != null) siteApps;

      # --- [HANDLERS]

      plist = pkgs.formats.plist { };
      typeHandlers =
        rows
        |> lib.concatMap (
          r:
          map (uti: lib.nameValuePair uti r.id) r.utis
          ++ map (ext: lib.nameValuePair "extension:${ext}" r.id) r.extensions
        )
        |> lib.listToAttrs
        |> plist.generate "default-type-handlers.plist";
      urlHandlers =
        rows
        |> lib.concatMap (r: map (scheme: lib.nameValuePair scheme r.id) r.schemes)
        |> lib.listToAttrs
        |> plist.generate "default-url-handlers.plist";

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
          ${lib.optionalString (copiedApps != [ ])
            "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ${lib.escapeShellArgs copiedApps}"
          }
          if ! report=''${ utiluti manage --type-file ${typeHandlers} --url-file ${urlHandlers}; } || [[ $report == *ERROR:* ]]; then
            printf '%s\n' "$report" >&2
            exit 1
          fi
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
              options = {
                id = lib.mkOption { type = lib.types.str; };
                path = lib.mkOption {
                  type = lib.types.nullOr lib.types.str;
                  default = null;
                };
                bins = lib.mkOption {
                  type = lib.types.attrsOf lib.types.str;
                  default = { };
                };
                utis = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                extensions = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
                schemes = lib.mkOption {
                  type = lib.types.listOf lib.types.str;
                  default = [ ];
                };
              };
            }
          );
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
            p = resolvedPath a;
          in
          {
            inherit (a)
              id
              utis
              extensions
              schemes
              ;
            path = p;
            bins = lib.mapAttrs (_: resolveBin p) a.appBins;
          }
        );

      # --- [PACKAGES]

      config.home.packages = [
        bundledCli
        defaultApplications
      ];

      # --- [DEFAULTS]

      config.targets.darwin.copyApps.enable = false;
      config.targets.darwin.defaults = lib.mkMerge (
        lib.concatLists (
          lib.mapAttrsToList (
            _: a:
            lib.optional (a.id != null && (a.sparkle || a.preventSleep || a.defaults != { })) {
              ${a.id} =
                lib.optionalAttrs a.sparkle {
                  SUEnableAutomaticChecks = true;
                  SUAutomaticallyUpdate = true;
                }
                // lib.optionalAttrs a.preventSleep { NSAppSleepDisabled = true; }
                // a.defaults;
            }
            ++ lib.optional (a.extraDefaults != { }) (
              lib.mapAttrs' (rel: val: lib.nameValuePair "${home}/${rel}" val) a.extraDefaults
            )
          ) siteApps
        )
      );

      # --- [CONFIG_FILES]

      config.home.file = lib.concatMapAttrs (
        _: a:
        lib.mapAttrs (_: text: {
          inherit text;
          force = true;
        }) a.staticFiles
      ) siteApps;
      config.local.jsonPatches = lib.mapAttrs (_: a: {
        inherit (a.jsonPatch)
          exe
          path
          indent
          create
          patch
          ;
        file = "${home}/${a.jsonPatch.file}";
      }) jsonPatchApps;

      # --- [ACTIVATION]

      config.local.activationStamps = {
        copyApps = lib.mkIf (config.local.copyAppPackages != [ ]) {
          paths = [ (lib.escapeShellArg copyAppsRoot) ];
        };
        setDefaultApplications.paths = map lib.escapeShellArg (
          copiedApps
          ++ [
            "${home}/Library/Preferences/com.apple.LaunchServices/com.apple.launchservices.secure.plist"
          ]
        );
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
              [[ -d $target ]] || /bin/mkdir -p "$target"
              run ${lib.getExe pkgs.rsync} --recursive --checksum --perms --links --copy-unsafe-links --specials --delete --chmod=+w ${appsEnv}/Applications/ "$target"
            ''
          );
        setDefaultApplications = lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ] ''
          run ${lib.getExe defaultApplications}
        '';
      };
    };
}
