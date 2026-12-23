{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.manifest) pins;
  applications = toolchains.darwinApplications config.local.applications;
  inherit (config.flake.lib) mkLintHome treefmt;
  option = type: default: mkOption { inherit type default; };
  checkoutCache = ".cache/.build";
  toolchains = import ./_toolchains.nix { inherit checkoutCache inputs lib; };
  tools = import ./_tools.nix { inherit lib; };
  inherit (toolchains)
    cacheRoot
    root
    userCache
    when
    ;
  repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues config.local.users));

  hkConfigs = [
    ".config/hk.pkl"
    "hk.pkl"
  ];

  # --- [SHELL_SCRIPT] -------------------------------------------------------------------

  quote =
    s:
    lib.replaceStrings [ root userCache ] [ "\${dev_root}" "\${XDG_CACHE_HOME:-$HOME/.cache}" ] (
      lib.escape [ "\\" "\"" "$" "`" ] s
    );
  renderVar =
    name: value:
    {
      string = ''export ${name}="${quote value}"'';
      set = ''
        ${name}=$(
          cd -- "$dev_root" || exit
          ${lib.replaceStrings [ root ] [ ''"''${dev_root}"'' ] value.command}
        ) && [[ -n ''$${name} ]] && export ${name} || unset ${name}'';
    }
    .${builtins.typeOf value};

  # --- [FLAKE_MODULE] -------------------------------------------------------------------

  envsFlakeModule =
    {
      config,
      flake-parts-lib,
      self,
      ...
    }:
    let
      top = config.devEnvs;
      file = rel: "${self}/${rel}";
      exists = rel: builtins.pathExists (file rel);
      relative = path: lib.removePrefix "${toString self.outPath}/" (toString path);
      normalize = rel: lib.removePrefix "/" (toString (/. + "/${rel}"));
      members =
        prefix:
        map (member: normalize (lib.head (lib.splitString "/*" "${prefix}/${member}"))) (
          lib.optionals (exists "${prefix}/pyproject.toml")
            (lib.importTOML (file "${prefix}/pyproject.toml")).tool.uv.workspace.members or [ ]
        );
      routes = lib.mapAttrs (
        _: prefixes: lib.unique (lib.concatMap (prefix: [ prefix ] ++ members prefix) prefixes)
      ) top.routes;
      routed = lib.concatLists (lib.attrValues top.routes);
      hk = lib.any exists hkConfigs;
    in
    {
      key = "platform:flakeModules.envs";
      imports = [
        inputs.treefmt-nix.flakeModule
        {
          key = "platform:options.flake.lib";
          options.flake.lib = option (types.lazyAttrsOf types.raw) { };
        }
      ];

      # --- [OPTIONS]

      options.devEnvs = {
        routes = option (types.attrsOf (types.listOf types.str)) { };
        watch = option (types.listOf types.path) [ ];
        grammars = option (types.nullOr types.path) null;
        repository = option (types.nullOr (types.enum (lib.attrNames repositories))) null;
      };
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        {
          config,
          pkgs,
          ...
        }:
        let
          cfg = config.devEnvs;
          doppler = lib.mapNullable (repository: repositories.${repository}.doppler) top.repository;
          step = types.either types.str (types.either (types.listOf types.str) (types.attrsOf types.str));
          command = types.submodule {
            options = {
              command = mkOption { type = types.str; };
              inputs = option (types.listOf types.str) [ ];
              files = option (types.listOf types.str) [ ];
            };
          };
          slice = types.submodule {
            options = {
              requires = option (types.listOf types.str) [ ];
              packages = option (types.listOf types.package) [ ];
              path = option (types.listOf types.str) [ ];
              links = option (types.attrsOf types.str) { };
              variables = option (types.attrsOf (types.nullOr (types.either types.str command))) { };
              setup = option (types.attrsOf step) { };
            }
            // lib.genAttrs (lib.attrNames rows) (_: option (types.nullOr (types.attrsOf types.raw)) null);
          };
          rows = toolchains.rows {
            inherit
              pkgs
              exists
              file
              routed
              ;
          };
          toolRows = tools {
            inherit
              pkgs
              exists
              file
              relative
              pins
              hk
              root
              ;
            inherit (toolchains) abiOf cacheRoot uvCache;
            inherit (top) grammars;
            lintHome = mkLintHome pkgs;
          };
          merge = lib.zipAttrsWith (
            _: values:
            let
              present = lib.remove null values;
              last = lib.findFirst (value: value != null) null (lib.reverseList values);
            in
            {
              list = lib.unique (lib.concatLists present);
              bool = lib.any lib.id present;
              set = merge (lib.filter lib.isAttrs present);
            }
            .${builtins.typeOf last + lib.optionalString (lib.isDerivation last) " package"} or last
          );
          bash = lib.getExe pkgs.bashInteractive;

          # --- [ENVIRONMENT]

          mkShell =
            name: requested:
            let
              closure = slice: lib.concatMap closure cfg.slices.${slice}.requires ++ [ slice ];
              slices = map (slice: cfg.slices.${slice}) (lib.unique (lib.concatMap closure requested));
              sliceVariables = lib.mergeAttrsList (
                [
                  { CACHE_DIR = cacheRoot; }
                  (lib.optionalAttrs (doppler != null) {
                    DOPPLER_PROJECT = doppler.project;
                    DOPPLER_CONFIG = doppler.config;
                  })
                ]
                ++ map (s: s.variables) slices
              );
              languages = lib.mapAttrs (
                language: row:
                let
                  specs = lib.concatMap (s: lib.optional (s.${language} != null) (row.resolve s.${language})) slices;
                in
                when (specs != [ ]) (merge specs)
              ) rows;
              rendered = lib.concatLists (
                lib.mapAttrsToList (
                  language: spec:
                  lib.optional (spec != null) (
                    rows.${language}.render spec {
                      inherit languages;
                      variables = sliceVariables;
                    }
                  )
                ) languages
              );
              fragments =
                rendered
                ++ toolRows {
                  inherit languages;
                  variables = sliceVariables;
                  packages = field "packages" (slices ++ rendered);
                };
              field = key: lib.concatMap (part: part.${key} or [ ]);
              packages = lib.unique (field "packages" (slices ++ fragments));
              variables = lib.filterAttrs (_: value: value != null) (
                lib.mergeAttrsList (
                  [ sliceVariables ]
                  ++ map (f: f.variables or { }) fragments
                  ++ [ (lib.mapAttrs (_: cache: "${cache.dir}/${cache.key}") caches) ]
                )
              );
              path =
                field "path" fragments
                ++ lib.concatLists (lib.reverseList (map (s: s.path) slices))
                ++ [ "${profile}/bin" ];
              caches = lib.mergeAttrsList (map (part: part.caches or { }) fragments);
              steps = lib.mergeAttrsList (map (part: part.setup or { }) (slices ++ fragments));
              direct = step: lib.filter (member: steps ? ${member}) steps.${step};
              members =
                step:
                lib.optionals (lib.isList steps.${step}) (
                  lib.concatMap (member: [ member ] ++ members member) (direct step)
                );
              links = lib.mergeAttrsList (
                map (part: part.links or { }) (slices ++ fragments)
                ++ lib.optional (name == "default") { ".cache/editor-tools" = "${editorTools}"; }
              );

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
              declaration = (pkgs.formats.json { }).generate "${name}-declaration.json" {
                inherit routes;
                route_watches = lib.unique (
                  map relative top.watch
                  ++ map (prefix: normalize "${prefix}/pyproject.toml") routed
                  ++ map normalize (field "route_watches" fragments)
                );
                route_probes = lib.unique (hkConfigs ++ map normalize (field "route_probes" fragments));
                entry_probes =
                  field "entry_probes" fragments
                  ++ lib.concatMap (var: var.value.files or [ ]) commandOrder
                  ++ lib.attrNames links;
                inputs = lib.unique (lib.concatMap (var: var.value.inputs or [ ]) commandOrder);
                caches = lib.mapAttrs (_: cache: cache.retire) caches;
              };
              activate = pkgs.writeText "${name}-activate" ''
                [[ -v dev_root ]] || {
                  dev_root=$(pwd -P)
                  until [[ -f $dev_root/flake.lock || -z $dev_root ]]; do dev_root=''${dev_root%/*}; done
                  dev_root=''${dev_root:-$PWD}
                }
                export PATH="''${SESSION_PATH_PRIORITY:+$SESSION_PATH_PRIORITY:}${
                  lib.concatMapStringsSep ":" quote path
                }''${PATH:+:$PATH}"
                ${lib.concatLines (lib.mapAttrsToList renderVar (lib.filterAttrs (_: builtins.isString) variables))}
                ${lib.concatMapStrings (var: renderVar var.name var.value + "\n") commandOrder}
                ${lib.concatMapAttrsStringSep "\n" (
                  link: target:
                  let
                    path = quote "${root}/${link}";
                  in
                  ''[[ "${path}" -ef ${target} ]] || { mkdir -p -- "${dirOf path}" && ln -sfn -- ${target} "${path}"; }''
                ) links}
              '';
              commandOrder =
                (lib.toposort (
                  a: b:
                  a.name != b.name
                  && lib.length (builtins.split "\\$\\{?${a.name}([^A-Za-z0-9_]|$)" b.value.command) > 1
                ) (lib.mapAttrsToList lib.nameValuePair (lib.filterAttrs (_: builtins.isAttrs) variables))).result
                  or (throw "devEnvs: command variables read each other in a cycle");
              editorTools =
                let
                  devExec = pkgs.writeShellScript "dev-exec" ''
                    set -Eeuo pipefail
                    case $0 in
                      */.cache/*) root=(--root "''${0%/.cache/*}") ;;
                      *) root=() ;;
                    esac
                    PATH=:$PATH:
                    PATH=''${PATH//":''${0%/*}:"/:}
                    exec ${lib.getExe pkgs.local.flakenv} exec "''${root[@]}" --dev-shell ${name} -- ${lib.getExe' pkgs.coreutils "env"} -u VIRTUAL_ENV "''${0##*/}" "$@"
                  '';
                in
                pkgs.runCommandLocal "${name}-editor-tools" { } ''
                  mkdir -p "$out/bin"
                  ${lib.getExe pkgs.fd} --max-depth 1 . ${profile}/bin -x ln -s ${devExec} "$out/bin/{/}"
                '';
              setup = pkgs.writeShellScriptBin "dev-setup" ''
                set -Eeuo pipefail
                shopt -s array_expand_once
                source ${activate}
                ${lib.concatMapAttrsStringSep "\n" (
                  step: row:
                  {
                    list = "step.${step}() { :; ${lib.concatMapStrings (member: "step.${member}; ") (direct step)}}";
                    string = "step.${step}() (\ncd -- \"$dev_root\"\n${
                      lib.replaceStrings [ root ] [ "\${dev_root}" ] row
                    }\n)";
                    set = "step.${step}() (\ncd -- \"${quote "${root}/${row.dir or "."}"}\"\n${
                      lib.replaceStrings [ root ] [ "\${dev_root}" ] row.run
                    }\n)";
                  }
                  .${builtins.typeOf row}
                ) steps}
                declare -Ar members=(${
                  lib.concatMapAttrsStringSep " " (
                    step: _: "[${step}]=${lib.escapeShellArg (toString (members step))}"
                  ) steps
                })
                declare -A run=()
                (( $# )) || set -- "''${!members[@]}"
                for step; do
                  [[ -v members[$step] ]] || { printf 'dev-setup: unknown step: %s\n' "$step" >&2; exit 64; }
                  run[$step]=
                done
                for step; do
                  for member in ''${members[$step]}; do unset -v "run[$member]"; done
                done
                set -- "''${!run[@]}"
                (( $# > 1 )) || { "step.$1"; exit; }
                printf 'dev-setup: running %s\n' "$*" >&2
                step() {
                  trap 'status=$? && (( ! status )) || printf "failed with status %s\n" "$status" >&2' EXIT
                  set -Eeuo pipefail
                  "step.$1"
                }
                export dev_root
                export -f step ${lib.concatMapStringsSep " " (step: "step.${step}") (lib.attrNames steps)}
                PARALLEL_SHELL=${bash} exec ${lib.getExe pkgs.parallel} --will-cite --halt soon,fail=1 --tagstring '==> {}' step ::: "$@"
              '';
              entry = pkgs.writeText "${name}-env" ''
                source ${activate}
                ${lib.optionalString (passthru.setup != null) ''export PATH="${setup}/bin:$PATH"''}
              '';
              passthru = {
                inherit languages editorTools;
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = when (steps != { }) setup;
              };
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
                export SHELL=${lib.escapeShellArg bash}
                [[ ! -v _FLAKENV_CAPTURE ]] || export _FLAKENV_ROUTES=${declaration}
                source ${entry}
                unset dev_root
              '';
            }
            // passthru
            // {
              inherit passthru;
              meta = { };
            };
        in
        {
          options.devEnvs = {
            slices = option (types.lazyAttrsOf slice) { };
            shells = option (types.lazyAttrsOf (types.listOf types.str)) { };
          };
          config =
            let
              shells = lib.mapAttrs mkShell (
                lib.mapAttrs' (slice: _: lib.nameValuePair "ci-${slice}" [ slice ]) cfg.slices // cfg.shells
              );
              setupApps = lib.mapAttrs' (name: shell: {
                name = "${name}-setup";
                value = {
                  program = shell.setup;
                  meta.description = "Idempotent workspace setup for ${name}";
                };
              }) (lib.filterAttrs (_: shell: shell.setup != null) shells);
            in
            {
              devShells = shells;
              apps =
                setupApps // lib.optionalAttrs (setupApps ? default-setup) { setup = setupApps.default-setup; };
              formatter = lib.mkIf hk pkgs.nixfmt-tree;
              treefmt = {
                imports = [ treefmt ];
                flakeFormatter = !hk;
              };
            };
        }
      );

      # --- [OUTPUTS]

      config.flake.lib.devEnvRoutes = { inherit routes; };
    };
in
{
  imports = [ envsFlakeModule ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.flakeModules.envs = envsFlakeModule;
  flake.lib.envs = {
    inherit (toolchains) fetchRustcSource;
    inherit applications;
  };
}
