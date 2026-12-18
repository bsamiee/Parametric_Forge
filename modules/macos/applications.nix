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
          appBins = lib.mkOption {
            type = lib.types.attrsOf lib.types.str;
            default = { };
          };
          backgroundArguments = lib.mkOption {
            type = lib.types.listOf lib.types.str;
            default = [ ];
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

      # --- [HANDLERS]

      handlers = lib.filterAttrs (_: row: lib.any (field: row.${field} != [ ]) handlerFields) hmApps;

      # --- [BUNDLED_CLI]

      bundledCli =
        pkgs.runCommandLocal "bundled-cli" { nativeBuildInputs = [ pkgs.makeBinaryWrapper ]; }
          ''
            mkdir -p "$out/bin"
            # Wrapped CLIs live in app installs outside the store, absent from the build sandbox
            assertExecutable() { :; }
            ${lib.concatMapAttrsStringSep "\n" (
              name: bin:
              "makeBinaryWrapper ${lib.escapeShellArg bin.path} \"$out/bin\"/${lib.escapeShellArg name} ${
                lib.concatStringsSep " " (
                  map (flag: "--add-flag ${lib.escapeShellArg flag}") bin.flags
                  ++ lib.mapAttrsToList (
                    variable: value: "--set ${lib.escapeShellArg variable} ${lib.escapeShellArg value}"
                  ) bin.environment
                )
              }"
            ) (lib.concatMapAttrs (_: app: app.bins) hmApps)}
          '';

      # --- [DEFAULT_APPLICATIONS]

      defaultApplications =
        let
          plistFile =
            name: kind: keys:
            lib.optionalString (keys != [ ]) (
              toString (
                pkgs.writeText "default-${name}-${kind}.plist" (
                  lib.generators.toPlist { escape = true; } (lib.genAttrs keys (_: handlers.${name}.id))
                )
              )
            );
          table =
            cell:
            lib.concatMapAttrsStringSep " " (
              name: row: "[${lib.escapeShellArg name}]=${lib.escapeShellArg (cell name row)}"
            ) handlers;
        in
        pkgs.writeShellApplication {
          name = "default-applications";
          runtimeInputs = [ pkgs.local.utiluti ];
          text = ''
            shopt -s array_expand_once inherit_errexit nullglob
            declare -A ids=(${table (_: row: row.id)})
            declare -A types=(${
              table (name: row: plistFile name "types" (row.utis ++ map (ext: "extension:${ext}") row.extensions))
            })
            declare -A urls=(${table (name: row: plistFile name "urls" row.schemes)})
            [[ ''${1-} != --file-types ]] || { shift; urls=(); }

            apply_handlers() {
              local registered report
              local -a args=()
              [[ -z ''${types[$1]-} ]] || args+=(--type-file "''${types[$1]}")
              [[ -z ''${urls[$1]-} ]] || args+=(--url-file "''${urls[$1]}")
              (( ''${#args[@]} )) || return 0
              registered=''${ utiluti app for-id "''${ids[$1]}"; } || return
              [[ -d "''${registered%%$'\n'*}" ]] || { printf 'Skipping unregistered app %s\n' "''${ids[$1]}" >&2; return 0; }
              # utiluti manage reports row failures in its output and exits successfully
              report=''${ utiluti manage "''${args[@]}"; } &&
                [[ $report != ERROR:* && $report != *$'\n'ERROR:* ]] && return 0
              printf 'Could not apply handlers for %s\n%s\n' "$1" "$report" >&2
              return 1
            }

            (( $# )) || set -- "''${!ids[@]}"
            status=0
            for app; do
              [[ -v ids[$app] ]] || { printf 'Unknown handler app: %s\n' "$app" >&2; exit 64; }
              apply_handlers "$app" || status=1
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
                  type = lib.types.attrsOf (
                    lib.types.coercedTo lib.types.str (path: { inherit path; }) (
                      lib.types.submodule {
                        options = {
                          path = lib.mkOption { type = lib.types.str; };
                          flags = lib.mkOption {
                            type = lib.types.listOf lib.types.str;
                            default = [ ];
                          };
                          environment = lib.mkOption {
                            type = lib.types.attrsOf lib.types.str;
                            default = { };
                          };
                        };
                      }
                    )
                  );
                  default = { };
                };
              };
            }
          );
          default = { };
        };
      };

      # --- [CATALOG]

      config.local.applications =
        siteApps
        |> lib.filterAttrs (_: a: a.id != null)
        |> lib.mapAttrs (
          _: a:
          let
            path = lib.defaultTo a.path (lib.mapNullable (app: "${copyAppsRoot}/${app}") a.copyApp);
          in
          lib.getAttrs ([ "id" ] ++ handlerFields) a
          // {
            inherit path;
            bins = lib.mapAttrs (
              _: bin: lib.optionalString (!lib.hasPrefix "/" bin) "${path}/" + bin
            ) a.appBins;
          }
        );

      # --- [PACKAGES]

      config.home.packages = [
        bundledCli
        defaultApplications
      ];

      # --- [DEFAULTS]

      config.targets.darwin.defaults = lib.concatMapAttrs (
        _: app: lib.optionalAttrs (app.id != null) { ${app.id} = app.defaults; }
      ) siteApps;

      # --- [ACTIVATION]

      # Stamp-gate copyApps on the applications store path and target dir so no-op switches skip rsync --checksum
      config.local.activationStamps.copyApps.paths = [ copyAppsRoot ];

      # Existing profiles keep their Launch Services selections, and scheme changes can need consent
      config.home.activation.setDefaultApplications =
        lib.hm.dag.entryAfter [ "writeBoundary" "copyApps" ]
          ''
            [[ -v oldGenPath || -e ${lib.escapeShellArg launchServices} ]] || run ${lib.getExe defaultApplications} --file-types
          '';
    };
}
