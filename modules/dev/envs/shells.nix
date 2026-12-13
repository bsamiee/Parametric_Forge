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
  toolchains = import ./_toolchains.nix { inherit inputs lib; };
  tools = import ./_tools.nix { inherit lib; };
  inherit (toolchains) root when;
  repositories = lib.mergeAttrsList (lib.catAttrs "repositories" (lib.attrValues config.local.users));

  # --- [SHELL_SCRIPT] -------------------------------------------------------------------

  locateRoot = ''
    __dev_cwd=''${ builtin pwd -P; } || exit "$?"
    __dev_root=$__dev_cwd
    until [[ -f ''${__dev_root%/}/flake.nix && -f ''${__dev_root%/}/flake.lock ]]; do
      [[ $__dev_root != / ]] || { __dev_root=$__dev_cwd; break; }
      __dev_root=''${__dev_root%/*}
      __dev_root=''${__dev_root:-/}
    done
    unset __dev_cwd
  '';
  quote = s: lib.replaceStrings [ root ] [ "\${__dev_root}" ] (lib.escape [ "\\" "\"" "$" "`" ] s);
  renderVar =
    name: value:
    let
      dir = quote (
        lib.findFirst (path: lib.hasPrefix "/" path || lib.hasPrefix root path) "${root}/${value.ifDir}" [
          value.ifDir
        ]
      );
      forms = {
        null = "unset ${name}";
        string = ''export ${name}="${quote value}"'';
        command = ''
          ${name}=$(
            cd -- "''${__dev_root}" || exit
            ${lib.replaceStrings [ root ] [ ''"''${__dev_root}"'' ] value.command}
          ) || exit "$?"
          export ${name}'';
        default = ''[[ -v ${name} ]] || export ${name}="${quote value.default}"'';
        ifDir = ''[[ -d "${dir}" ]] && export ${name}="${dir}" || unset ${name}'';
      };
    in
    forms.${builtins.typeOf value} or forms.${lib.head (lib.attrNames value)};
  # Session priority entries stay ahead of every directory the environment prepends
  pinHostPath = ''
    [[ -z ''${SESSION_PATH_PRIORITY-} ]] || {
      __dev_path=":''${PATH-}:"
      IFS=: read -ra __dev_priority <<<"$SESSION_PATH_PRIORITY"
      for __dev_entry in "''${__dev_priority[@]}"; do
        while [[ $__dev_path == *":$__dev_entry:"* ]]; do __dev_path=''${__dev_path//":$__dev_entry:"/:}; done
      done
      __dev_path=''${__dev_path#:}
      export PATH="$SESSION_PATH_PRIORITY''${__dev_path:+:''${__dev_path%:}}"
      unset __dev_path __dev_entry __dev_priority
    }
  '';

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
      # Route prefix holding a uv workspace also routes every workspace member
      workspace =
        prefix:
        let
          lock = normalize "${prefix}/uv.lock";
          inherit (lib.importTOML (file lock)) manifest package;
        in
        lib.optional (exists lock) {
          inherit lock;
          members = map (
            pkg: normalize "${prefix}/${pkg.source.editable or pkg.source.directory or pkg.source.virtual}"
          ) (lib.filter (pkg: lib.elem pkg.name manifest.members) package);
        };
      routes = lib.mapAttrs (
        _: prefixes:
        lib.unique (
          lib.concatMap (prefix: [ prefix ] ++ lib.concatMap (w: w.members) (workspace prefix)) prefixes
        )
      ) top.routes;
      hk = lib.any exists [
        "hk.pkl"
        ".config/hk.pkl"
      ];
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
          operation = types.attrTag (
            lib.genAttrs [ "command" "default" "ifDir" ] (_: mkOption { type = types.str; })
          );
          step = types.either types.str (types.either (types.listOf types.str) (types.attrsOf types.str));
          slice = types.submodule {
            options = {
              requires = option (types.listOf types.str) [ ];
              packages = option (types.listOf types.package) [ ];
              path = option (types.listOf types.str) [ ];
              variables = option (types.attrsOf (types.nullOr (types.either types.str operation))) { };
              setup = option (types.attrsOf step) { };
              hook = option types.lines "";
            }
            // lib.genAttrs (lib.attrNames rows) (_: option (types.nullOr (types.attrsOf types.raw)) null);
          };
          rows = toolchains.rows {
            inherit pkgs exists file;
            slices = lib.attrValues cfg.slices;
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
            inherit (top) grammars;
            lintHome = mkLintHome pkgs;
          };
          # Slices merge per language: lists take the union, bools OR, attrsets merge, other values the last
          kind =
            value:
            {
              true = "derivation";
            }
            .${lib.boolToString (lib.isDerivation value)} or (builtins.typeOf value);
          merge = lib.zipAttrsWith (
            _: values:
            lib.foldl' (
              a: b:
              {
                null = a;
                list = lib.unique (a ++ b);
                bool = a || b;
                set = merge [
                  a
                  b
                ];
              }
              .${kind b} or b
            ) (lib.head values) (lib.tail values)
          );

          # --- [ENVIRONMENT]

          mkShell =
            name: requested:
            let
              closure = slice: lib.concatMap closure cfg.slices.${slice}.requires ++ [ slice ];
              slices = map (slice: cfg.slices.${slice}) (lib.unique (lib.concatMap closure requested));
              sliceVariables = lib.mergeAttrsList (
                [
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
              sliceRows = {
                variables = sliceVariables;
                packages = field "packages" slices;
              };
              fragments =
                lib.concatLists (
                  lib.mapAttrsToList (
                    language: spec: lib.optional (spec != null) (rows.${language}.render spec sliceRows)
                  ) languages
                )
                ++ toolRows {
                  inherit languages;
                  names = map lib.getName sliceRows.packages;
                };
              field = key: parts: lib.concatMap (part: part.${key} or [ ]) parts;
              packages = lib.unique (field "packages" (slices ++ fragments));
              variables = sliceVariables // lib.mergeAttrsList (map (f: f.variables or { }) fragments);
              path = field "path" fragments ++ lib.concatLists (lib.reverseList (map (s: s.path) slices));
              hook = lib.concatLines (lib.filter (h: h != "") (map (s: s.hook) slices));
              steps =
                lib.zipAttrsWith
                  (
                    _: rows:
                    {
                      true.steps = lib.unique (lib.concatMap (r: r.steps) rows);
                      false = lib.last rows;
                    }
                    .${lib.boolToString (lib.all (r: r ? steps) rows)}
                  )
                  (
                    map (lib.mapAttrs (
                      _: value:
                      {
                        string.run = value;
                        list.steps = value;
                      }
                      .${builtins.typeOf value} or value
                    )) (lib.concatMap (part: lib.optional (part ? setup) part.setup) (slices ++ fragments ++ editor))
                  );
              # Editors outside any shell run the default shell's executables at `.cache/editor-tools/bin`
              editor = lib.optional (name == "default") {
                setup.editor = "nix build --no-update-lock-file --out-link .cache/editor-tools .#devShells.${pkgs.stdenv.hostPlatform.system}.default.editorTools";
              };
              editorTools = pkgs.runCommandLocal "${name}-editor-tools" { } ''
                mkdir -p "$out/bin"
                for exe in ${profile}/bin/*; do ln -s ${pkgs.writeShellScript "dev-exec" ''
                  ${locateRoot}
                  export PATH="${profile}/bin''${PATH:+:''${PATH}}"
                  ${environment}
                  unset __dev_root
                  exec ${profile}/bin/"''${0##*/}" "$@"
                ''} "$out/bin/''${exe##*/}"; done
              '';
              expand =
                step: lib.defaultTo [ step ] (lib.mapNullable (lib.concatMap expand) (steps.${step}.steps or null));
              referenced = lib.concatMap (row: row.steps or [ ]) (lib.attrValues steps);
              environment = ''
                ${lib.optionalString (path != [ ])
                  ''export PATH="${lib.concatMapStringsSep ":" quote path}''${PATH:+:''${PATH}}"''
                }
                ${pinHostPath}
                ${lib.concatLines (lib.mapAttrsToList renderVar variables)}
              '';
              setupApp = pkgs.writeShellApplication {
                name = "dev-setup";
                runtimeInputs = lib.sortOn (p: p.meta.priority or lib.meta.defaultPriority) packages;
                text = ''
                  declare -A plan=(${
                    lib.concatMapAttrsStringSep " " (
                      step: _: "[${lib.escapeShellArg step}]=${lib.escapeShellArg (toString (lib.unique (expand step)))}"
                    ) steps
                  })
                  (( $# )) || set -- ${lib.escapeShellArgs (lib.subtractLists referenced (lib.attrNames steps))}
                  leaves=()
                  for step; do
                    [[ -n ''${plan[$step]-} ]] || { printf 'dev-setup: unknown step %s\n' "$step" >&2; exit 2; }
                    read -ra expanded <<<"''${plan[$step]}"
                    leaves+=("''${expanded[@]}")
                  done
                  ${locateRoot}
                  ${environment}
                  declare -A ran=()
                  for leaf in "''${leaves[@]}"; do
                    [[ -z ''${ran[$leaf]-} ]] || continue
                    ran[$leaf]=1
                    case $leaf in
                      ${lib.concatStrings (
                        lib.mapAttrsToList (step: row: ''
                          ${lib.escapeShellArg step})
                            (
                              cd -- "${quote "${root}/${row.dir or "."}"}"
                              ${lib.replaceStrings [ root ] [ "\${__dev_root}" ] row.run}
                            ) ;;
                        '') (lib.filterAttrs (_: row: row ? run) steps)
                      )}
                    esac
                  done
                '';
              };
              profile = pkgs.buildEnv {
                name = "${name}-env";
                # First declared provider wins among packages of equal priority
                paths = lib.imap0 (
                  index: package:
                  lib.setPrio (
                    (package.meta.priority or lib.meta.defaultPriority) * (lib.length packages + 1) + index
                  ) package
                ) (packages ++ lib.optional (steps != { }) setupApp);
                pathsToLink = [
                  "/bin"
                  "/share"
                ];
                derivationArgs.allowSubstitutes = true;
              };
              bash = lib.getExe pkgs.bashInteractive;
              passthru = {
                inherit profile languages editorTools;
                # Release of each executable, which runners outside Nix install to match the shell
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = when (steps != { }) setupApp;
                # Manifests read beyond the tracked Nix and toolchain files flakenv already watches
                watchFiles = lib.unique (field "watches" fragments);
              };
            in
            # Shell without stdenv: Nix sources `$stdenv/setup`, which only runs the hook
            builtins.derivation {
              inherit name;
              inherit (pkgs.stdenv.hostPlatform) system;
              builder = bash;
              args = [
                "-ec"
                ''${lib.getExe' pkgs.coreutils "ln"} -s ${profile} "$out"''
              ];
              stdenv = pkgs.writeTextDir "setup" ''
                : ''${outputs:=out}
                runHook() { unset -f runHook; eval "$shellHook"; }
              '';
              shellHook = ''
                # nix develop per-shell temporary directory is removed, never left behind
                [[ ''${NIX_BUILD_TOP-} != */nix-shell.* ]] || {
                  ${lib.getExe' pkgs.coreutils "rm"} -rf -- "$NIX_BUILD_TOP"
                  [[ -d ''${NIX_BUILD_TOP%/*} ]] && export TMPDIR=''${NIX_BUILD_TOP%/*} || unset TMPDIR
                }
                unset NIX_BUILD_TOP TEMP TEMPDIR TMP
                [[ ''${SHELL-} != /noshell && ''${SHELL-} != /sbin/nologin ]] || export SHELL=${lib.escapeShellArg bash}
                unset NIX_BUILD_CORES NIX_STORE builder name out shellHook stdenv system dontAddDisableDepTrack outputs
                PATH=":''${PATH-}:"
                PATH=''${PATH//:\/path-not-set:/:}
                PATH=''${PATH#:}
                PATH=''${PATH%:}
                export PATH="${profile}/bin''${PATH:+:''${PATH}}"
                ${locateRoot}
                ${environment}
                ${hook}
                ${lib.optionalString (variables ? PATH || hook != "") pinHostPath}
                unset __dev_root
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

      config.flake.lib.devEnvRoutes = {
        inherit routes;
        route_watches = lib.unique (
          map relative (
            lib.concatMap (
              path:
              {
                directory = lib.filesystem.listFilesRecursive path;
              }
              .${builtins.readFileType path} or [ path ]
            ) (top.watch ++ lib.optional (top.grammars != null) top.grammars)
          )
          ++ lib.concatMap (lib.concatMap (prefix: map (w: w.lock) (workspace prefix))) (
            lib.attrValues top.routes
          )
        );
      };
    };
in
{
  imports = [ envsFlakeModule ];

  # --- [DEFINITIONS] --------------------------------------------------------------------

  devEnvs = {
    repository = lib.head (lib.catAttrs "flakeRepository" (lib.attrValues config.local.users));
    routes.zellij-statusbar = [ "packages/zellij-statusbar" ];
    watch = [ ../../packages/pins.json ];
  };

  perSystem =
    { pkgs, ... }:
    {
      devEnvs = {
        slices = {
          # SDK-clean inspection; formatting and workflow lint run through `nix fmt`
          default = {
            packages = [
              pkgs.jq
              pkgs.luajitPackages.luacheck
              pkgs.nix-diff
              pkgs.nix-tree
              pkgs.shellcheck
              pkgs.local.ty
            ];
          };
          zellij-statusbar.rust.project = "packages/zellij-statusbar";
        };
        shells = {
          default = [ "default" ];
          zellij-statusbar = [ "zellij-statusbar" ];
        };
      };
    };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  flake.flakeModules.envs = envsFlakeModule;
  flake.lib.envs = { inherit (toolchains) fetchRustcSource; };
}
