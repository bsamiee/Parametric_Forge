{
  cargoHome,
  config,
  inputs,
  lib,
  nixFor,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.flake.lib.ciNixConf) base;
  inherit (config.local) sandboxServices sandboxVariables;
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
    {
      flake-parts-lib,
      self,
      withSystem,
      ...
    }:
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
          toml = pkgs.formats.toml { };
          program = package: package.meta.mainProgram;
          without = directory: ''
            PATH=:$PATH:
            until [[ $PATH != *:${directory}:* ]]; do PATH=''${PATH//:${directory}:/:}; done
            PATH=''${PATH#:}
            PATH=''${PATH%:}
          '';
          rows = import ./_toolchains.nix {
            inherit
              cargoHome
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
            definition: name: _:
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
              links = every "links" // definition;
              steps =
                every "setup"
                // lib.optionalAttrs (definition != { }) {
                  sandbox.run = "${lib.getExe pkgs.local.boatparty} start";
                };
              launchers = lib.concatMap (launchers: launchers pkgs.stdenv.hostPlatform) (
                lib.catAttrs "launchers" (lib.attrValues (lib.intersectAttrs tools rows))
              );
              programs = lib.optionals (definition != { }) (
                lib.subtractLists unrouted (
                  lib.unique (
                    sandbox.programs
                    ++ lib.optionals sandbox.drivers (map program (all "drivers") ++ [ setup.meta.mainProgram ])
                  )
                )
              );
              routed =
                lib.optional (programs != [ ])
                  "${
                    pkgs.linkFarm "${name}-sandbox" (
                      lib.genAttrs' programs (called: lib.nameValuePair "bin/${called}" (lib.getExe pkgs.local.boatparty))
                    )
                  }/bin";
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
                  if type -P sccache >/dev/null; then
                    export ${lib.concatMapStringsSep " " (key: "${key}=sccache") launchers} SCCACHE_BASEDIRS="${
                      lib.concatStringsSep ":" (all "basedirs" ++ [ "$PRJ_ROOT" ])
                    }"
                  else
                    unset ${toString launchers} SCCACHE_BASEDIRS
                  fi
                ''}
                ${lib.optionalString (links != { }) ''
                  link() { [[ -z $2 || $1 -ef $2 ]] || { mkdir -p -- "''${1%/*}" && ln -sfn -- "$2" "$1"; }; }
                  ${lib.concatMapAttrsStringSep "\n" (link: target: ''link "$PRJ_ROOT/${link}" "${target}"'') links}
                  unset -f link
                ''}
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
                      root=$(CDPATH="" cd -- "''${0%/*}" && pwd) tool=(${pkgs.writeShellScript "dev-unrouted" ''
                        unset VIRTUAL_ENV
                        ${lib.concatMapStrings (directory: without ''"${directory}"'') routed}
                        exec "$@"
                      ''} "''${0##*/}" "$@")
                      ${without ''"$root"''}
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
                bare = bare.${name};
                flakenv = facts;
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = if steps == { } then null else setup;
              };
              entry = pkgs.writeText "${name}-env" ''
                source ${activate}
                export PATH="${
                  lib.concatMapStrings (path: "${path}:") (routed ++ lib.optional (steps != { }) "${setup}/bin")
                }$PATH"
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

          # --- [SANDBOX]

          sandbox = config.devSandbox;
          bare = lib.mapAttrs (mkShell { }) cfg;
          unrouted = [
            "bash"
            "git"
            "nix"
            "sh"
            "ssh"
          ];
          definition =
            let
              target = withSystem "x86_64-linux" (
                { config, pkgs, ... }:
                {
                  inherit (pkgs.local) flakenv sccache;
                  inherit (pkgs.stdenv.hostPlatform) system;
                  inherit (nixFor pkgs) version;
                  shell = config.devShells.default.bare;
                }
              );
              stored =
                if pkgs.stdenv.hostPlatform.system == target.system then
                  toString
                else
                  package: builtins.unsafeDiscardStringContext "${package}";
              shell = stored target.shell;
              flakenv = stored target.flakenv;
              sccache = stored target.sccache;
              image = "$HOME/.local/nix/store.sqsh";
              settings =
                lib.generators.toKeyValue
                  {
                    mkKeyValue = lib.generators.mkKeyValueDefault {
                      mkValueString =
                        value: lib.concatMapStringsSep " " (lib.generators.mkValueStringDefault { }) (lib.toList value);
                    } " = ";
                  }
                  (
                    removeAttrs base [
                      "max-free"
                      "min-free"
                    ]
                  );
              store = {
                name = "store";
                check = ''test ! -e "${image}" || mountpoint -q /nix/store'';
                run = ''
                  sudo rm -rf /nix/.rw-store /nix/var
                  mkdir -p /nix/.ro-store /nix/.rw-store/store /nix/.rw-store/work /nix/store /nix/var/nix
                  sudo mount -t squashfs -o loop,ro "${image}" /nix/.ro-store
                  sudo mount -t overlay overlay -o lowerdir=/nix/.ro-store,upperdir=/nix/.rw-store/store,workdir=/nix/.rw-store/work /nix/store
                  nix-store --load-db < /nix/store/nix-path-registration
                '';
              };
              nix = {
                name = "nix";
                check = ''test "$(nix --version 2>/dev/null)" = "nix (Nix) ${target.version}"'';
                run = ''
                  sudo install -d -o "$(id -u)" -g "$(id -g)" /nix /nix/var /nix/var/nix
                  printf '%s\n' '*' '!.boatignore' > /nix/.boatignore
                  curl -fsSL https://releases.nixos.org/nix/nix-${target.version}/nix-static-${target.system} |
                    install -D -m 0755 /dev/stdin ~/.local/bin/nix
                  ln -sf nix ~/.local/bin/nix-store
                  install -D -m 0644 /dev/stdin ~/.config/nix/nix.conf <<'END'
                  ${settings}
                  END
                '';
              };
              tools = {
                name = "tools";
                check = "test -e ${flakenv} -a -e ${sccache}";
                run = ''
                  nix build --no-link ${flakenv} ${sccache}
                  nix profile remove ${lib.getName target.flakenv} ${lib.getName target.sccache}
                  nix profile add ${flakenv} ${sccache}
                  nix-store --realise --ignore-unknown ${shell}
                '';
              };
              stated = lib.recursiveUpdate {
                version = 1;
                base.auto_refresh = true;
                run.env = sandboxVariables pkgs // {
                  PATH = "$HOME/.nix-profile/bin:$HOME/.local/bin:$PATH";
                  XDG_CACHE_HOME = "$HOME/.local/cache";
                };
              } sandbox.definition;
              pack = ''
                install -D -m 0644 "$(nix build --impure --no-link --print-out-paths --argstr paths "$(
                  printf '%s\n' "$(readlink -f ~/.nix-profile)" ${builtins.storeDir}/*-source
                )" --argstr records "$(
                  printf '%s\n' "$XDG_CACHE_HOME"/${lib.getName target.flakenv}/*/*/shell.json
                )" --expr '
                  { paths, records }:
                  with import ${inputs.nixpkgs} { system = "${target.system}"; config = { }; overlays = [ ]; };
                  callPackage ${inputs.nixpkgs}/nixos/lib/make-squashfs.nix {
                    comp = "zstd -Xcompression-level 3";
                    storeContents = map builtins.storePath (
                      lib.splitString "\n" paths
                      ++ map (record: (lib.importJSON record).selection.facts.script) (lib.splitString "\n" records)
                    );
                  }
                ')" "${image}.new"
                mv "${image}.new" "${image}"
              '';
            in
            lib.optionalAttrs (sandbox.definition != { }) {
              "boatparty.toml" = "${toml.generate "boatparty.toml" (
                stated
                // {
                  setup = [ store ] ++ stated.setup or [ ];
                  ensure = [
                    nix
                    tools
                  ]
                  ++ stated.ensure or [ ];
                  service = sandboxServices pkgs ++ stated.service or [ ];
                  base = stated.base // {
                    warm = "${stated.base.warm or ""}\n${pack}";
                  };
                }
              )}";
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
          options.devSandbox = {
            definition = option toml.type { };
            programs = option (types.listOf (types.coercedTo types.package program types.str)) [ ];
            drivers = option types.bool true;
          };
          options.devEnvs = option (types.lazyAttrsOf environment) {
            default = lib.concatMapAttrs (
              tool: row: lib.optionalAttrs (lib.any exists row.manifests) { ${tool} = { }; }
            ) rows;
          };
          config =
            let
              shells = lib.mapAttrs (mkShell definition) cfg;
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

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local = {
    sandboxVariables = option (types.functionTo (types.attrsOf types.str)) (_: { });
    sandboxServices = option (types.functionTo (types.listOf (types.attrsOf types.anything))) (_: [ ]);
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args.toolchainsFor =
    pkgs:
    import ./_toolchains.nix {
      inherit
        cargoHome
        inputs
        lib
        pkgs
        ;
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.flakeModules = { inherit envs; };
}
