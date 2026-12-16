{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local.manifest) pins;
  inherit (config.flake.lib) mkLintHome treefmt;
  option = type: default: mkOption { inherit type default; };
  # Xcode opens every folder below a root Package.swift except ones named `.build`, so checkout caches sit in one
  checkoutCache = ".cache/.build";
  toolchains = import ./_toolchains.nix { inherit checkoutCache inputs lib; };
  tools = import ./_tools.nix { inherit lib; };
  inherit (toolchains) cacheRoot root when;
  repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues config.local.users));

  # Manifests a toolchain row or tool row reads, watched in the root and every route prefix, existing or not
  manifests = [
    ".config/hk.pkl"
    ".python-version"
    ".venv/pyvenv.cfg"
    "CMakePresets.json"
    "Package.swift"
    "global.json"
    "hk.pkl"
    "package.json"
    "pnpm-lock.yaml"
    "pyproject.toml"
    "rust-toolchain.toml"
    "sgconfig.yml"
    "vcpkg.json"
  ];

  # --- [SHELL_SCRIPT] -------------------------------------------------------------------

  quote =
    s:
    lib.replaceStrings [ root "@cache@" ] [ "\${dev_root}" "\${XDG_CACHE_HOME:-$HOME/.cache}" ] (
      lib.escape [ "\\" "\"" "$" "`" ] s
    );
  # Command output sets its variable, and an empty or failed one leaves it unset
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
      # Project files travel as root-relative strings, so evaluated watches carry no store path context
      file = rel: "${self}/${rel}";
      exists = rel: builtins.pathExists (file rel);
      relative = path: lib.removePrefix "${toString self.outPath}/" (toString path);
      normalize = rel: lib.removePrefix "/" (toString (/. + "/${rel}"));
      # Route prefix holding a uv workspace also routes the folders its member globs name
      members =
        prefix:
        map (member: normalize (lib.head (lib.splitString "/*" "${prefix}/${member}"))) (
          lib.optionals (exists "${prefix}/pyproject.toml")
            (lib.importTOML (file "${prefix}/pyproject.toml")).tool.uv.workspace.members or [ ]
        );
      routes = lib.mapAttrs (
        _: prefixes: lib.unique (lib.concatMap (prefix: [ prefix ] ++ members prefix) prefixes)
      ) top.routes;
      hk = lib.any exists [
        "hk.pkl"
        ".config/hk.pkl"
      ];
      devEnvRoutes = {
        inherit routes;
        route_watches = lib.unique (
          lib.concatMap (prefix: map (name: normalize "${prefix}/${name}") manifests) (
            [ "." ] ++ lib.concatLists (lib.attrValues top.routes)
          )
          ++ map relative (
            lib.concatMap (
              path:
              {
                directory = lib.filesystem.listFilesRecursive path;
              }
              .${builtins.readFileType path} or [ path ]
            ) (top.watch ++ lib.optional (top.grammars != null) top.grammars)
          )
          # Xcode and xcode-select updates move the SDK that C, C++ and Swift environments name
          ++ [
            "/Applications/Xcode.app/Contents/version.plist"
            "/var/db/xcode_select_link"
          ]
        );
      };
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
        # Directory of tree-sitter `<language>.js` grammars that ast-grep custom languages build from
        grammars = option (types.nullOr types.path) null;
        # Platform user data row naming this project, whose Doppler scope every shell exports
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
          slice = types.submodule {
            options = {
              requires = option (types.listOf types.str) [ ];
              packages = option (types.listOf types.package) [ ];
              path = option (types.listOf types.str) [ ];
              # Root-relative symlinks to store paths that every shell entry writes, rooted by the shell's own profile
              links = option (types.attrsOf types.str) { };
              variables = option (types.attrsOf (
                types.nullOr (types.either types.str (types.attrTag { command = mkOption { type = types.str; }; }))
              )) { };
              setup = option (types.attrsOf step) { };
            }
            // lib.genAttrs (lib.attrNames rows) (_: option (types.nullOr (types.attrsOf types.raw)) null);
          };
          rows = toolchains.rows {
            inherit pkgs exists file;
          };
          toolRows = tools {
            inherit
              pkgs
              exists
              file
              pins
              hk
              root
              ;
            inherit (toolchains) abiOf cacheRoot uvCache;
            inherit (top) grammars;
            lintHome = mkLintHome pkgs;
          };
          # Slices merge per language: lists take the union, bools OR, attrsets merge, other values the last stated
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
            # Packages are sets that merge whole
            .${builtins.typeOf last + lib.optionalString (lib.isDerivation last) " package"} or last
          );
          bash = lib.getExe pkgs.bashInteractive;

          # --- [ENVIRONMENT]

          # `live` maps each keyed cache folder to the keys every shell of the flake holds in it
          mkShell =
            live: name: requested:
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
                      variables = sliceVariables;
                    }
                  )
                ) languages
              );
              # Tool rows read every package a slice or language row adds
              fragments =
                rendered
                ++ toolRows {
                  inherit languages;
                  variables = sliceVariables;
                  packages = field "packages" (slices ++ rendered);
                };
              field = key: lib.concatMap (part: part.${key} or [ ]);
              packages = lib.unique (field "packages" (slices ++ fragments));
              # Each keyed cache points its variable at this shell's own child folder
              variables = lib.filterAttrs (_: value: value != null) (
                lib.mergeAttrsList (
                  [ sliceVariables ]
                  ++ map (f: f.variables or { }) fragments
                  ++ lib.mapAttrsToList (_: cache: { ${cache.variable} = "${cache.dir}/${cache.key}"; }) caches
                )
              );
              path =
                field "path" fragments
                ++ lib.concatLists (lib.reverseList (map (s: s.path) slices))
                ++ [ "${profile}/bin" ];
              roots = lib.mergeAttrsList (map (part: part.roots or { }) (slices ++ fragments));
              gcRoots = pkgs.linkFarm "${name}-roots" roots;
              # Keyed cache folders `{ variable, dir, key, remove }` hold one child per key, and each cache's setup step removes
              # every child no shell of the flake keys through its own command on `$1`
              caches = lib.mergeAttrsList (map (part: part.caches or { }) fragments);
              steps = lib.mergeAttrsList (
                map (part: part.setup or { }) (slices ++ fragments)
                ++ [
                  (lib.mapAttrs (
                    _: cache:
                    ''[[ ! -d "${cache.dir}" ]] || ${lib.getExe pkgs.fd} --max-depth 1 --type directory --hidden --no-ignore ${
                      lib.concatMapStringsSep " " (key: "--exclude ${lib.escapeShellArg key}") live.${cache.dir}
                    } . "${cache.dir}" -x ${bash} -c ${lib.escapeShellArg cache.remove} remove''
                  ) caches)
                ]
              );
              referenced = lib.concatLists (lib.filter lib.isList (lib.attrValues steps));
              # Editors outside any shell run the default shell's executables at `.cache/editor-tools/bin`
              links = lib.mergeAttrsList (
                map (part: part.links or { }) (slices ++ fragments)
                ++ lib.optional (name == "default") { ".cache/editor-tools" = "${editorTools}"; }
              );

              profile = pkgs.buildEnv {
                name = "${name}-env";
                # First declared provider wins among packages of equal priority; merging meta keeps the
                # outputsToInstall that lib.setPrio's overrideAttrs resets to out (shellcheck's binary is in bin)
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
                derivationArgs.allowSubstitutes = true;
              };
              staticVars = lib.filterAttrs (_: builtins.isString) variables;
              dynamicVars = lib.filterAttrs (_: builtins.isAttrs) variables;
              editorDynamicVars = removeAttrs dynamicVars [ "VIRTUAL_ENV" ];
              editorDynamicHash = builtins.substring 0 16 (
                builtins.hashString "sha256" (builtins.toJSON editorDynamicVars)
              );
              routesFile = (pkgs.formats.json { }).generate "${name}-routes.json" devEnvRoutes;
              # Project root is the nearest locked flake above the working folder, unless the caller names it
              staticActivate = pkgs.writeText "${name}-static-activate" ''
                [[ -v dev_root ]] || {
                  dev_root=$(pwd -P)
                  until [[ -f $dev_root/flake.lock || -z $dev_root ]]; do dev_root=''${dev_root%/*}; done
                  dev_root=''${dev_root:-$PWD}
                }
                export PATH="''${SESSION_PATH_PRIORITY:+$SESSION_PATH_PRIORITY:}${
                  lib.concatMapStringsSep ":" quote path
                }''${PATH:+:$PATH}"
                ${lib.concatLines (lib.mapAttrsToList renderVar staticVars)}
              '';
              activate = pkgs.writeText "${name}-activate" ''
                source ${staticActivate}
                ${lib.concatLines (lib.mapAttrsToList renderVar dynamicVars)}
              '';
              # Editors start servers from any folder; dynamic probes bake once per config + Xcode version
              editorTools =
                let
                  bakeDynamic = pkgs.writeShellScript "bake-editor-env" ''
                    set -Eeuo pipefail
                    dev_root=$1 cache=$2 stamp=$3
                    source ${staticActivate}
                    ${lib.concatLines (lib.mapAttrsToList renderVar editorDynamicVars)}
                    mkdir -p -- "''${cache%/*}"
                    tmp="$cache.$$"
                    trap 'rm -f -- "$tmp"' EXIT
                    {
                      printf '%s\n' "$stamp"
                      ${lib.concatMapStrings (varName: ''
                        [[ ! -v ${varName} ]] || printf 'export %s=%q\n' ${lib.escapeShellArg varName} "''$${varName}"
                      '') (lib.attrNames editorDynamicVars)}
                    } >"$tmp"
                    mv -f -- "$tmp" "$cache"
                  '';
                  devExec = pkgs.writeShellScript "dev-exec" ''
                    case $0 in
                      /*/.cache/*) dev_root=''${0%/.cache/*} ;;
                      */.cache/*) dev_root=$(cd -- "''${0%/.cache/*}" && pwd -P) ;;
                    esac
                    source ${staticActivate}
                    ${lib.optionalString (editorDynamicVars != { }) ''
                      _cache="$dev_root/.cache/editor-tools.env"
                      ${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ''
                        _xdev=''${DEVELOPER_DIR:-''${ /usr/bin/readlink /var/db/xcode_select_link 2>/dev/null || printf /Applications/Xcode.app/Contents/Developer; }}
                        _xplist="$_xdev/../version.plist"
                      ''}
                      _stamp="# ${editorDynamicHash}:''${HOME-}:''${XDG_DATA_HOME-}${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin ":\${_xdev}:\${TOOLCHAINS-}:\${EXTERNAL_TOOLCHAINS_DIR-}"}"
                      _held=
                      [[ -r $_cache${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin " && ( ! -e $_xplist || $_cache -nt $_xplist )"} ]] && IFS= read -r _held <"$_cache"
                      [[ $_held == "$_stamp" ]] || ${bakeDynamic} "$dev_root" "$_cache" "$_stamp" 2>/dev/null || :
                      if [[ -r $_cache ]]; then source "$_cache"; else ${lib.concatLines (lib.mapAttrsToList renderVar editorDynamicVars)} fi
                      unset _cache _stamp _held${lib.optionalString pkgs.stdenv.hostPlatform.isDarwin " _xdev _xplist"}
                    ''}
                    # One language server can serve several uv workspaces with different interpreters.
                    unset VIRTUAL_ENV
                    exec ${profile}/bin/"''${0##*/}" "$@"
                  '';
                in
                pkgs.runCommandLocal "${name}-editor-tools" { } ''
                  mkdir -p "$out/bin"
                  for exe in ${profile}/bin/*; do ln -s ${devExec} "$out/bin/''${exe##*/}"; done
                '';
              # Each step is a function: a command runs in its folder, a group calls its members in order; independent top-level steps run in parallel
              setup = pkgs.writeShellScriptBin "dev-setup" ''
                set -Eeuo pipefail
                shopt -s array_expand_once
                source ${activate}
                ${lib.optionalString (roots != { }) ''
                  mkdir -p -- "$dev_root/.cache"
                  nix build --out-link "$dev_root/.cache/dev-roots" ${gcRoots}
                ''}
                ${lib.concatMapAttrsStringSep "\n" (
                  step: row:
                  {
                    list = "step.${step}() { :; ${
                      lib.concatMapStrings (member: "step.${member}; ") (lib.filter (lib.flip lib.hasAttr steps) row)
                    }}";
                    string = "step.${step}() (\ncd -- \"$dev_root\"\n${
                      lib.replaceStrings [ root ] [ "\${dev_root}" ] row
                    }\n)";
                    set = "step.${step}() (\ncd -- \"${quote "${root}/${row.dir or "."}"}\"\n${
                      lib.replaceStrings [ root ] [ "\${dev_root}" ] row.run
                    }\n)";
                  }
                  .${builtins.typeOf row}
                ) steps}
                (( $# )) || set -- ${lib.escapeShellArgs (lib.subtractLists referenced (lib.attrNames steps))}
                for step; do
                  declare -F "step.$step" >/dev/null || { printf 'dev-setup: unknown step: %s\n' "$step" >&2; exit 64; }
                done
                if (( $# <= 1 )); then
                  (( ! $# )) || "step.$1"
                  exit 0
                fi
                logs=$(mktemp -d)
                trap 'rm -rf -- "$logs"' EXIT
                declare -A jobs=()
                declare -a failed=()
                for step; do
                  "step.$step" >"$logs/$step.log" 2>&1 &
                  jobs[$!]=$step
                done
                for pid in "''${!jobs[@]}"; do
                  step=''${jobs[$pid]}
                  if wait "$pid"; then
                    [[ ! -s $logs/$step.log ]] || { printf '==> %s\n' "$step"; cat -- "$logs/$step.log"; }
                  else
                    failed+=("$step")
                    printf '==> %s (failed)\n' "$step" >&2
                    [[ ! -s $logs/$step.log ]] || cat -- "$logs/$step.log" >&2
                  fi
                done
                (( ''${#failed[@]} == 0 )) || { printf 'dev-setup: failed steps: %s\n' "''${failed[*]}" >&2; exit 1; }
              '';
              entry = pkgs.writeText "${name}-env" ''
                source ${activate}
                ${lib.concatLines (
                  lib.mapAttrsToList (
                    link: target:
                    ''mkdir -p -- "${quote "${root}/${dirOf link}"}" && ln -sfn -- ${lib.escapeShellArg target} "${quote "${root}/${link}"}"''
                  ) links
                )}
                ${lib.optionalString (steps != { }) ''export PATH="${setup}/bin:$PATH"''}
              '';
              passthru = {
                inherit languages editorTools caches;
                # Release of each executable, which runners outside Nix install to match the shell
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = when (steps != { }) setup;
              };
            in
            # Output links the environment through bash's own ln, as coreutils ln closes the log pipe before exit and Nix kills a builder whose log ends
            builtins.derivation {
              inherit name;
              inherit (pkgs.stdenv.hostPlatform) system;
              builder = bash;
              args = [
                "-c"
                ''enable ln && ln -s ${entry} "$out"''
              ];
              outputs = [ "out" ];
              # Nix's own bookkeeping goes, and its temporary folder too, which `nix develop` leaves behind
              shellHook = ''
                PATH=$nix_saved_PATH
                [[ ''${NIX_BUILD_TOP-} != */nix-shell.* ]] || { rmdir -- "$NIX_BUILD_TOP"; export TMPDIR=''${NIX_BUILD_TOP%/*}; }
                unset NIX_BUILD_CORES NIX_BUILD_TOP NIX_STORE TEMP TEMPDIR TMP builder dontAddDisableDepTrack name out outputs system
                export SHELL=${lib.escapeShellArg bash}
                [[ ! -v _FLAKENV_CAPTURE ]] || export _FLAKENV_ROUTES=${routesFile}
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
              shells = lib.mapAttrs (mkShell live) (
                lib.mapAttrs' (slice: _: lib.nameValuePair "ci-${slice}" [ slice ]) cfg.slices // cfg.shells
              );
              live = lib.zipAttrsWith (_: lib.unique) (
                lib.concatMap (shell: lib.mapAttrsToList (_: cache: { ${cache.dir} = cache.key; }) shell.caches) (
                  lib.attrValues shells
                )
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
              # hk formats every other language of a project holding its configuration
              formatter = lib.mkIf hk pkgs.nixfmt-tree;
              treefmt = {
                imports = [ treefmt ];
                flakeFormatter = !hk;
                flakeCheck = !hk;
              };
            };
        }
      );

      # --- [OUTPUTS]

      # flakenv routes folders and watches files from this row alone, so evaluating it needs no system
      config.flake.lib.devEnvRoutes = devEnvRoutes;
    };
in
{
  imports = [ envsFlakeModule ];

  # --- [OUTPUTS] ------------------------------------------------------------------------

  _module.args = { inherit checkoutCache; };
  flake.flakeModules.envs = envsFlakeModule;
  flake.lib.envs = { inherit (toolchains) fetchRustcSource; };
}
