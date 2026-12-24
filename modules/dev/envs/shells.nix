{
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  option = type: default: mkOption { inherit type default; };

  # --- [MERGE] --------------------------------------------------------------------------

  merge = lib.zipAttrsWith (
    _: stated:
    let
      values = lib.remove null stated;
      last = if values == [ ] then null else lib.last values;
    in
    {
      list = lib.unique (lib.concatLists values);
      bool = lib.any lib.id values;
      set = if lib.isDerivation last then last else merge values;
    }
    .${builtins.typeOf last} or last
  );

  # --- [FLAKE_MODULE] -------------------------------------------------------------------

  envs =
    { flake-parts-lib, self, ... }:
    let
      relative = path: lib.removePrefix "/" (toString (/. + "/${path}"));
      exists = path: builtins.pathExists "${self}/${path}";
      text = path: lib.optionalString (exists path) (builtins.readFile "${self}/${path}");
    in
    {
      key = "platform:flakeModules.envs";
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        {
          config,
          options,
          pkgs,
          ...
        }:
        let
          cfg = config.devEnvs;
          inherit (config) devShellInputs;
          projects =
            tool:
            cfg
            |> lib.attrValues
            |> lib.catAttrs tool
            |> lib.remove null
            |> map (spec: spec.project or ".")
            |> lib.unique;
          bash = lib.getExe pkgs.bashInteractive;
          rows = import ./_toolchains.nix {
            inherit
              exists
              inputs
              lib
              pkgs
              relative
              text
              ;
            inherit projects;
          };
          environment = types.submodule {
            options = {
              requires = option (types.listOf types.str) [ ];
              folders = option (types.listOf types.str) [ ];
              packages = option (types.listOf types.package) [ ];
              variables = option (types.attrsOf (types.nullOr types.str)) { };
              links = option (types.attrsOf types.str) { };
              setup = option (types.attrsOf (
                types.coercedTo types.str (run: { inherit run; }) (
                  types.submodule {
                    options = {
                      dir = option types.str ".";
                      needs = option (types.listOf types.str) [ ];
                      run = mkOption { type = types.lines; };
                    };
                  }
                )
              )) { };
            }
            // lib.mapAttrs (_: _: option (types.nullOr (types.attrsOf types.raw)) null) rows;
          };

          # --- [ENVIRONMENT]

          mkShell =
            name: _:
            let
              closure = member: lib.concatMap closure cfg.${member}.requires ++ [ member ];
              members = map (member: cfg.${member}) (lib.unique (closure name));
              tools = lib.concatMapAttrs (
                tool: row:
                let
                  stated = lib.remove null (lib.catAttrs tool members);
                in
                lib.optionalAttrs (stated != [ ]) {
                  ${tool} = row.render (merge (map (spec: row.defaults spec // spec) stated));
                }
              ) rows;
              parts = lib.attrValues tools ++ members;
              all = field: lib.concatMap (part: part.${field} or [ ]) parts;
              every = field: lib.mergeAttrsList (map (part: part.${field} or { }) parts);
              packages = lib.unique (all "packages");
              variables = every "variables";
              links = every "links";
              steps = every "setup";
              launchers = all "launchers";
              profile = pkgs.buildEnv {
                name = "${name}-env";
                paths = lib.imap0 (
                  index: package:
                  package
                  // {
                    meta = package.meta or { } // {
                      priority = (package.meta.priority or lib.meta.defaultPriority) * (lib.length packages + 1) + index;
                    };
                  }
                ) packages;
                pathsToLink = [
                  "/bin"
                  "/share/aclocal"
                  "/share/cmake"
                  "/share/pkgconfig"
                  "/share/zsh"
                ];
                derivationArgs = {
                  allowSubstitutes = true;
                  preferLocalBuild = false;
                };
              };
              sorted = lib.toposort (
                a: b:
                a.name != b.name && builtins.match ".*\\$(\\{[!#]?)?${a.name}([^A-Za-z0-9_].*)?" b.value != null
              ) (lib.attrsToList (lib.filterAttrs (_: value: value != null) variables));
              ordered =
                sorted.result or (throw "devEnvs.${name}: cyclic variable reference: ${
                  lib.concatMapStringsSep " -> " (variable: variable.name) sorted.cycle
                }");
              activate = pkgs.writeText "${name}-activate" ''
                PRJ_ROOT=$PWD
                until [[ -f $PRJ_ROOT/flake.lock || -z $PRJ_ROOT ]]; do PRJ_ROOT=''${PRJ_ROOT%/*}; done
                PRJ_ROOT=''${PRJ_ROOT:-$PWD} XDG_CACHE_HOME=''${XDG_CACHE_HOME:-$HOME/.cache}
                export PRJ_ROOT XDG_CACHE_HOME PATH="${
                  lib.concatMapStrings (path: "${path}:") (all "path")
                }${profile}/bin''${PATH:+:$PATH}"
                ${lib.concatMapStrings (key: "unset ${key}\n") (
                  lib.attrNames (lib.filterAttrs (_: v: v == null) variables)
                )}
                ${lib.concatMapStrings (variable: ''
                  ${variable.name}="${variable.value}"; [[ -n ''$${variable.name} ]] && export ${variable.name} || unset ${variable.name}
                '') ordered}
                ${lib.optionalString (launchers != [ ]) ''
                  case ''${CI-} in
                    ""|0|[Ff][Aa][Ll][Ss][Ee]) _cache=1 ;;
                    *) _cache=''${SCCACHE_BUCKET-}''${SCCACHE_AZURE_BLOB_CONTAINER-}''${SCCACHE_GCS_BUCKET-}''${SCCACHE_REDIS_ENDPOINT-}''${SCCACHE_REDIS_CLUSTER_ENDPOINTS-}''${SCCACHE_MEMCACHED_ENDPOINT-}''${SCCACHE_WEBDAV_ENDPOINT-}''${SCCACHE_OSS_BUCKET-}''${SCCACHE_COS_BUCKET-}
                       [[ ''${SCCACHE_GHA_ENABLED-} =~ ^([Tt][Rr][Uu][Ee]|[Oo][Nn]|1)$ && -n ''${ACTIONS_RESULTS_URL-} && -n ''${ACTIONS_RUNTIME_TOKEN-} ]] && _cache=1 ;;
                  esac
                  if [[ -n $_cache ]] && type -P sccache >/dev/null; then
                    export ${lib.concatMapStringsSep " " (key: "${key}=sccache") launchers}
                  else
                    unset ${toString launchers}
                  fi
                  unset _cache
                ''}
                ${lib.concatMapAttrsStringSep "\n" (link: target: ''
                  [[ "$PRJ_ROOT/${link}" -ef ${lib.escapeShellArg target} ]] || { mkdir -p -- "$PRJ_ROOT/${dirOf link}" && ln -sfn -- ${lib.escapeShellArg target} "$PRJ_ROOT/${link}"; }
                '') links}
              '';
              makefile = pkgs.writeText "${name}-setup.mk" (
                ''
                  .SILENT:
                  .PHONY: all ${toString (lib.attrNames steps)}
                  all: ${toString (lib.attrNames steps)}
                ''
                + lib.concatMapAttrsStringSep "\n" (
                  step: row:
                  "${step}: ${toString (lib.filter (need: steps ? ${need}) (row.needs or [ ]))}\n\t"
                  + pkgs.writeShellScript "${name}-step-${step}" ''
                    set -Eeuo pipefail
                    unset -v MAKEFLAGS MAKELEVEL MFLAGS
                    cd -- "$PRJ_ROOT/${row.dir or "."}"
                    ${row.run}
                  ''
                ) steps
              );
              setup = pkgs.writeShellScriptBin "dev-setup" ''
                source ${activate}
                exec ${lib.getExe pkgs.gnumake} --jobs --no-builtin-rules --no-print-directory --file=${makefile} "$@"
              '';
              editorTools =
                pkgs.runCommandLocal "${name}-editor-tools"
                  {
                    tool = pkgs.writeShellScript "dev-exec" ''
                      root=$(CDPATH="" cd -- "''${0%/*}" && pwd) PATH=:$PATH: tool=(env -u VIRTUAL_ENV "''${0##*/}" "$@")
                      until [[ $PATH != *:"$root":* ]]; do PATH=''${PATH//:"$root":/:}; done
                      PATH=''${PATH#:}
                      PATH=''${PATH%:}
                      until [[ -f $root/flake.lock || -z $root ]]; do root=''${root%/*}; done
                      type -P flakenv >/dev/null && exec flakenv exec --root "$root" --dev-shell ${name} -- "''${tool[@]}"
                      exec nix develop "$root#${name}" --command "''${tool[@]}"
                    '';
                  }
                  ''
                    shopt -s nullglob
                    mkdir -p "$out/bin"
                    for path in ${profile}/bin/*; do ln -s "$tool" "$out/bin/''${path##*/}"; done
                  '';
              facts = {
                drv = builtins.unsafeDiscardStringContext entry.drvPath;
                script = builtins.unsafeDiscardStringContext entry.outPath;
                inherit enter;
                read = map relative (
                  lib.unique (
                    devShellInputs.read
                    ++ all "read"
                    ++ routeInputs
                    ++ [
                      "flake.nix"
                      "flake.lock"
                    ]
                  )
                );
                find = map relative (
                  lib.unique (
                    devShellInputs.find
                    ++ all "find"
                    ++ lib.optionals (options.devEnvs.highestPrio == (lib.mkOptionDefault null).priority) (
                      lib.concatMap (row: row.manifests) (lib.attrValues rows)
                    )
                  )
                );
                inherit (devShellInputs) list;
                watch = lib.attrNames links ++ all "watch";
                variables = lib.attrNames variables ++ launchers;
              };
              passthru = {
                inherit editorTools;
                flakenv = facts;
                flakenvFiles = {
                  routes = pkgs.writeText "flakenv-routes.json" (builtins.toJSON enter);
                  facts = pkgs.writeText "${name}-flakenv.json" (builtins.toJSON facts);
                };
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = if steps == { } then null else setup;
              };
              entry = pkgs.writeText "${name}-env" ''
                source ${activate}
                ${lib.optionalString (steps != { }) ''export PATH="${setup}/bin:$PATH"''}
              '';
            in
            builtins.derivation {
              inherit name;
              inherit (pkgs.stdenv.hostPlatform) system;
              builder = bash;
              args = [
                "-c"
                ''enable ln && ln -s ${entry} "$out"''
              ];
              outputs = [ "out" ];
              shellHook = ''
                PATH=$nix_saved_PATH
                [[ ''${NIX_BUILD_TOP-} != */nix-shell.* ]] || { rmdir -- "$NIX_BUILD_TOP"; export TMPDIR=''${NIX_BUILD_TOP%/*}; }
                unset NIX_BUILD_CORES NIX_BUILD_TOP NIX_STORE TEMP TEMPDIR TMP builder dontAddDisableDepTrack name out outputs system
                source ${entry}
              '';
            }
            // passthru
            // {
              inherit passthru;
              meta = { };
            };

          # --- [FOLDERS]

          enter = lib.concatMapAttrs (name: environment: lib.genAttrs (foldersOf environment) (_: name)) cfg;
          routeInputs = projects "python" |> lib.remove "." |> map (project: "${project}/pyproject.toml");
          members =
            project:
            map (member: lib.head (lib.splitString "/*" "${project}/${member}"))
              (fromTOML (text "${project}/pyproject.toml")).tool.uv.workspace.members or [ ];
          foldersOf =
            environment:
            let
              pythonProject = environment.python.project or ".";
            in
            lib.attrValues (lib.getAttrs (lib.attrNames rows) environment)
            |> map (tool: tool.project or ".")
            |> lib.remove "."
            |> (
              folders:
              map relative (
                folders ++ lib.optionals (pythonProject != ".") (members pythonProject) ++ environment.folders
              )
            );
        in
        {
          options.devShellInputs = lib.genAttrs [ "read" "list" "find" ] (
            _: option (types.listOf types.str) [ ]
          );
          options.devEnvs = option (types.lazyAttrsOf environment) {
            default = lib.concatMapAttrs (
              tool: row: lib.optionalAttrs (lib.any exists row.manifests) { ${tool} = { }; }
            ) rows;
          };
          config =
            let
              shells = lib.mapAttrs mkShell cfg;
              setups = lib.filterAttrs (_: setup: setup != null) (lib.mapAttrs (_: shell: shell.setup) shells);
            in
            {
              devShells = shells;
              apps = lib.mapAttrs' (name: program: {
                name = if name == "default" then "setup" else "${name}-setup";
                value = {
                  inherit program;
                  meta.description = "Set the ${name} environment's checkout up";
                };
              }) setups;
            };
        }
      );
    };
in
{
  imports = [ envs ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.flakeModules = { inherit envs; };
}
