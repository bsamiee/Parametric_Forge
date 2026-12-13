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
              variables = option (types.attrsOf (
                types.nullOr (types.either types.str (types.attrTag { command = mkOption { type = types.str; }; }))
              )) { };
              setup = option (types.attrsOf step) { };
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
              fragments =
                lib.concatLists (
                  lib.mapAttrsToList (
                    language: spec:
                    lib.optional (spec != null) (
                      rows.${language}.render spec {
                        variables = sliceVariables;
                        packages = field "packages" slices;
                      }
                    )
                  ) languages
                )
                ++ toolRows {
                  inherit languages;
                  names = map lib.getName (field "packages" slices);
                };
              field = key: lib.concatMap (part: part.${key} or [ ]);
              packages = lib.unique (field "packages" (slices ++ fragments));
              variables = lib.filterAttrs (_: value: value != null) (
                lib.mergeAttrsList ([ sliceVariables ] ++ map (f: f.variables or { }) fragments)
              );
              path =
                field "path" fragments
                ++ lib.concatLists (lib.reverseList (map (s: s.path) slices))
                ++ [ "${profile}/bin" ];
              # Editors outside any shell run the default shell's executables at `.cache/editor-tools/bin`
              steps = lib.mergeAttrsList (
                map (part: part.setup or { }) (slices ++ fragments)
                ++ lib.optional (name == "default") {
                  editor = "nix build --out-link .cache/editor-tools ${editorTools}";
                }
              );
              referenced = lib.concatLists (lib.filter lib.isList (lib.attrValues steps));

              profile = pkgs.buildEnv {
                name = "${name}-env";
                # First declared provider wins among packages of equal priority
                paths = lib.imap0 (
                  index: package:
                  lib.setPrio (
                    (package.meta.priority or lib.meta.defaultPriority) * (lib.length packages + 1) + index
                  ) package
                ) packages;
                pathsToLink = [
                  "/bin"
                  "/share"
                ];
                derivationArgs.allowSubstitutes = true;
              };
              # Project root is the nearest locked flake above the working folder, unless the caller names it
              activate = pkgs.writeText "${name}-activate" ''
                [[ -v dev_root ]] || {
                  dev_root=$(pwd -P)
                  until [[ -f $dev_root/flake.lock || -z $dev_root ]]; do dev_root=''${dev_root%/*}; done
                  dev_root=''${dev_root:-$PWD}
                }
                export PATH="''${SESSION_PATH_PRIORITY:+$SESSION_PATH_PRIORITY:}${
                  lib.concatMapStringsSep ":" quote path
                }''${PATH:+:$PATH}"
                ${lib.concatLines (lib.mapAttrsToList renderVar variables)}
              '';
              # Editors start servers from any folder, so a link under the checkout's `.cache` names the root
              editorTools = pkgs.runCommandLocal "${name}-editor-tools" { } ''
                mkdir -p "$out/bin"
                for exe in ${profile}/bin/*; do ln -s ${pkgs.writeShellScript "dev-exec" ''
                  [[ $0 != /*/.cache/* ]] || dev_root=''${0%/.cache/*}
                  source ${activate}
                  # One language server can serve several uv workspaces with different interpreters.
                  unset VIRTUAL_ENV
                  exec ${profile}/bin/"''${0##*/}" "$@"
                ''} "$out/bin/''${exe##*/}"; done
              '';
              # Each step is a function: a command runs in its folder, a group calls its members in order
              setup = pkgs.writeShellScriptBin "dev-setup" ''
                set -euo pipefail
                source ${activate}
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
                for step; do "step.$step"; done
              '';
              entry = pkgs.writeText "${name}-env" ''
                source ${activate}
                ${lib.optionalString (steps != { }) ''export PATH="${setup}/bin:$PATH"''}
              '';
              passthru = {
                inherit languages editorTools;
                # Release of each executable, which runners outside Nix install to match the shell
                versions = lib.listToAttrs (
                  map (p: lib.nameValuePair (p.meta.mainProgram or (lib.getName p)) (p.versions or p.version)) (
                    lib.filter (p: p ? version) packages
                  )
                );
                setup = when (steps != { }) setup;
              };
            in
            # Output links the environment, so building a shell realises everything entering it reads
            builtins.derivation {
              inherit name;
              inherit (pkgs.stdenv.hostPlatform) system;
              builder = bash;
              args = [
                "-c"
                ''${lib.getExe' pkgs.coreutils "ln"} -s ${entry} "$out"''
              ];
              outputs = [ "out" ];
              # Nix's own bookkeeping goes, and its temporary folder too, which `nix develop` leaves behind
              shellHook = ''
                PATH=$nix_saved_PATH
                [[ ''${NIX_BUILD_TOP-} != */nix-shell.* ]] || { rmdir -- "$NIX_BUILD_TOP"; export TMPDIR=''${NIX_BUILD_TOP%/*}; }
                unset NIX_BUILD_CORES NIX_BUILD_TOP NIX_STORE TEMP TEMPDIR TMP builder dontAddDisableDepTrack name out outputs system
                export SHELL=${lib.escapeShellArg bash}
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
      config.flake.lib.devEnvRoutes = {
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
          # Xcode updates move the SDK that C, C++ and Swift environments name
          ++ [ "/Applications/Xcode.app/Contents/version.plist" ]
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
