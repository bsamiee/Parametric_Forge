{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.manifest) pins;
  option = type: default: mkOption { inherit type default; };
  state = fact: builtins.traceVerbose (builtins.toJSON fact);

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
      exists = path: state { find = [ (relative path) ]; } (builtins.pathExists "${self}/${path}");
      text =
        path:
        lib.optionalString (exists path) (
          state { read = [ (relative path) ]; } (builtins.readFile "${self}/${path}")
        );
    in
    {
      key = "platform:flakeModules.envs";
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        { config, pkgs, ... }:
        let
          cfg = config.devEnvs;
          bash = lib.getExe pkgs.bashInteractive;
          rows = import ./_toolchains.nix {
            inherit
              exists
              inputs
              lib
              pins
              pkgs
              relative
              text
              ;
            projects =
              tool: lib.unique (map (environment: environment.${tool}.project or ".") (lib.attrValues cfg));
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
              variables = lib.filterAttrs (_: value: value != null) (every "variables");
              links = every "links";
              steps = every "setup";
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
              ordered =
                (lib.toposort (
                  a: b:
                  a.name != b.name
                  && lib.any (open: lib.hasInfix (open + a.name) b.value) [
                    "$"
                    "\${"
                  ]
                ) (lib.attrsToList variables)).result;
              activate = state { watch = lib.attrNames links ++ all "watch"; } (
                pkgs.writeText "${name}-activate" ''
                  PRJ_ROOT=$PWD
                  until [[ -f $PRJ_ROOT/flake.lock || -z $PRJ_ROOT ]]; do PRJ_ROOT=''${PRJ_ROOT%/*}; done
                  PRJ_ROOT=''${PRJ_ROOT:-$PWD} XDG_CACHE_HOME=''${XDG_CACHE_HOME:-$HOME/.cache}
                  export PRJ_ROOT XDG_CACHE_HOME PATH="${
                    lib.concatMapStrings (path: "${path}:") (all "path")
                  }${profile}/bin''${PATH:+:$PATH}"
                  ${lib.concatMapStrings (variable: ''
                    ${variable.name}="${variable.value}"; [[ -n ''$${variable.name} ]] && export ${variable.name} || unset ${variable.name}
                  '') ordered}
                  ${lib.concatMapAttrsStringSep "\n" (link: target: ''
                    [[ $PRJ_ROOT/${link} -ef ${target} ]] || { mkdir -p -- "$PRJ_ROOT/${dirOf link}" && ln -sfn -- ${target} "$PRJ_ROOT/${link}"; }
                  '') links}
                ''
              );
              makefile = pkgs.writeText "${name}-setup.mk" (
                ''
                  SHELL := ${bash}
                  .SHELLFLAGS := -Eeuo pipefail -c
                  .ONESHELL:
                  .SILENT:
                  .PHONY: all ${toString (lib.attrNames steps)}
                  all: ${toString (lib.attrNames steps)}
                ''
                + lib.concatMapAttrsStringSep "\n" (
                  step: row:
                  "${step}: ${toString (lib.filter (need: steps ? ${need}) (row.needs or [ ]))}\n"
                  + lib.concatMapStringsSep "\n" (line: "\t${lib.replaceStrings [ "$" ] [ "$$" ] line}") (
                    [
                      "unset -v MAKEFLAGS MAKELEVEL MFLAGS"
                      ''cd -- "$PRJ_ROOT/${row.dir or "."}"''
                    ]
                    ++ lib.splitString "\n" row.run
                  )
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
                      root=$(cd -- "''${0%/*}" && pwd) PATH=:$PATH: tool=(env -u VIRTUAL_ENV "''${0##*/}" "$@")
                      PATH=''${PATH//:"$root":/:}
                      until [[ -f $root/flake.lock || -z $root ]]; do root=''${root%/*}; done
                      type -P flakenv >/dev/null && exec flakenv exec --root "$root" --dev-shell ${name} -- "''${tool[@]}"
                      exec nix develop "$root#${name}" --command "''${tool[@]}"
                    '';
                  }
                  ''
                    mkdir -p "$out/bin"
                    for path in ${profile}/bin/*; do ln -s "$tool" "$out/bin/''${path##*/}"; done
                  '';
              passthru = {
                inherit editorTools;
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

          members =
            project:
            map (member: lib.head (lib.splitString "/*" "${project}/${member}"))
              (fromTOML (text "${project}/pyproject.toml")).tool.uv.workspace.members or [ ];
          foldersOf =
            environment:
            lib.attrValues (lib.getAttrs (lib.attrNames rows) environment)
            |> map (tool: tool.project or ".")
            |> lib.remove "."
            |> lib.concatMap (project: [ project ] ++ members project)
            |> (folders: map relative (folders ++ environment.folders));
        in
        {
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
              devShells = state {
                enter = lib.concatMapAttrs (name: environment: lib.genAttrs (foldersOf environment) (_: name)) cfg;
              } shells;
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
