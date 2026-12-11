{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  inherit (config.local) users;
  flakeSystems = config.systems;
  rootMarker = "@root@";

  # --- [LEGACY_ENV_SCHEMA] --------------------------------------------------------------

  # Retained solely as hook data for mkEnvHook (direnv.nix) without emitting devShells; deleted atomically in Phase 08
  commandType = types.submodule { options.command = mkOption { type = types.str; }; };
  valueType = types.either types.str commandType;
  stepType = types.submodule {
    options = {
      dir = mkOption {
        type = types.str;
        default = ".";
      };
      run = mkOption { type = types.str; };
    };
  };
  envType = types.submodule {
    options = {
      repository = mkOption {
        type = types.enum (lib.concatMap (user: lib.attrNames user.repositories) (lib.attrValues users));
      };
      subpaths = mkOption {
        type = types.listOf (types.strMatching "[A-Za-z0-9._/*-]+");
        default = [ ];
      };
      activate = mkOption {
        type = types.bool;
        default = false;
      };
      systems = mkOption {
        type = types.listOf (types.enum flakeSystems);
        default = flakeSystems;
      };
      packages = mkOption {
        type = types.functionTo (types.listOf types.package);
        default = _: [ ];
      };
      rust = mkOption {
        type = types.nullOr (types.either types.path (types.attrsOf types.anything));
        default = null;
      };
      path = mkOption {
        type = types.functionTo (types.listOf valueType);
        default = _: [ ];
      };
      variables = mkOption {
        type = types.functionTo (types.attrsOf (types.nullOr valueType));
        default = _: { };
      };
      setup = mkOption {
        type = types.functionTo (types.listOf stepType);
        default = _: [ ];
      };
    };
  };
  legacyRootFunction = ''
    __env_root_find() {
      __env_root=$1 __env_repo=
      while :; do
        if [ -d "$__env_root/.git" ]; then
          __env_repo=$__env_root
          return 0
        elif [ -f "$__env_root/.git" ]; then
          read -r __env_repo <"$__env_root/.git" || :
          __env_repo=''${__env_repo#gitdir: }
          case $__env_repo in
            /*) ;;
            *) __env_repo=$__env_root/$__env_repo ;;
          esac
          case $__env_repo in
            */worktrees/*)
              __env_repo=''${__env_repo%/worktrees/*}
              __env_repo=''${__env_repo%/.git}
              return 0
              ;;
          esac
          __env_repo=
        fi
        [ -n "$__env_root" ] || return 1
        __env_root=''${__env_root%/*}
      done
    }
  '';
  atLegacyRoot = lib.replaceStrings [ rootMarker ] [ "\${__env_root}" ];
  legacyShellValue =
    value:
    if lib.isAttrs value then
      ''"$(${lib.replaceStrings [ rootMarker ] [ ''"$__env_root"'' ] value.command})"''
    else
      ''"${atLegacyRoot (lib.escape [ "\\" "\"" "$" "`" ] value)}"'';
  mkLegacyEnv =
    pkgs: name: row:
    let
      args = {
        inherit pkgs;
        root = rootMarker;
      };
      variables = row.variables args;
      steps = row.setup args;
      packages = row.packages pkgs ++ lib.optional (row.rust != null) (mkRustToolchain pkgs row.rust);
      set = lib.filterAttrs (_: value: value != null) variables;
      enter =
        tail:
        lib.concatLines (
          [
            (lib.concatStringsSep " " (
              [ "PATH=${lib.concatStringsSep ":" (map legacyShellValue (row.path args) ++ tail)}" ]
              ++ lib.mapAttrsToList (k: v: "${k}=${legacyShellValue v}") set
            ))
            "export ${toString ([ "PATH" ] ++ lib.attrNames set)}"
          ]
          ++ lib.optional (
            set != variables
          ) "unset ${toString (lib.attrNames (removeAttrs variables (lib.attrNames set)))}"
        );
      setup = pkgs.writeShellApplication {
        name = "${name}-setup";
        runtimeInputs = packages;
        text = ''
          ${legacyRootFunction}
          __env_root_find "$PWD" || __env_root=$PWD
          ${enter [ ''"$PATH"'' ]}
          ${lib.concatMapStrings (step: ''
            (cd ${legacyShellValue "${rootMarker}/${step.dir}"} && ${atLegacyRoot step.run})
          '') steps}
        '';
      };
      tools = pkgs.buildEnv {
        name = "${name}-env";
        paths = packages ++ lib.optional (steps != [ ]) setup;
        pathsToLink = [
          "/bin"
          "/share"
        ];
      };
    in
    {
      inherit tools;
      enter = enter [
        ''"${tools}/bin"''
        ''"$PATH"''
      ];
      names = [ "PATH" ] ++ lib.attrNames variables;
    };
  mkEnvHook =
    {
      pkgs,
      devRoot,
      repositories,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) system;
      rows = lib.filterAttrs (
        _: row: row.activate && lib.elem system row.systems && lib.elem row.repository repositories
      ) config.local.envs;
      built = lib.mapAttrs (mkLegacyEnv pkgs) rows;
      coverage = lib.concatLists (
        lib.mapAttrsToList (
          name: row:
          map (subpath: {
            inherit name subpath;
            inherit (row) repository;
          }) (if row.subpaths == [ ] then [ "" ] else row.subpaths)
        ) rows
      );
      arms = map (
        {
          name,
          subpath,
          repository,
        }:
        let
          repo = lib.escapeShellArg "${devRoot}/${repository}:";
        in
        if subpath == "" then
          "${repo}*) _e=${name} ;;"
        else
          "${repo}/${subpath}|${repo}/${subpath}/*) _e=${name} ;;"
      ) (lib.sort (a: b: lib.stringLength a.subpath > lib.stringLength b.subpath) coverage);
    in
    assert lib.assertMsg (lib.allUnique (
      map (arm: "${arm.repository}/${arm.subpath}") coverage
    )) "local.envs: activated rows cover one directory twice";
    ''
      ${legacyRootFunction}
      __env_keep() {
        local _n _v
        for _n in "$@"; do
          if eval "[ -n \"\''${$_n+x}\" ]"; then
            eval "_v=\$$_n"
            printf -v _v %q "$_v"
            __DEV_ENV_UNDO="$__DEV_ENV_UNDO export $_n=$_v;"
          else
            __DEV_ENV_UNDO="$__DEV_ENV_UNDO unset $_n;"
          fi
        done
      }
      __env_leave() {
        [ -n "''${__DEV_ENV-}" ] || return 0
        eval "$__DEV_ENV_UNDO"
        unset __DEV_ENV __DEV_ENV_UNDO
      }
      __env_hook() {
        local _e=
        if __env_root_find "$PWD"; then
          case "$__env_repo:''${PWD#"$__env_root"}" in
            ${lib.concatLines arms}
          esac
        fi
        if [ "$_e|$__env_root" != "''${__DEV_ENV-}" ]; then
          __env_leave
          case $_e in
            ${lib.concatMapAttrsStringSep "\n" (name: env: ''
              ${name})
                __DEV_ENV_UNDO=
                __env_keep ${toString env.names}
                ${env.enter}
                export __DEV_ENV="$_e|$__env_root" __DEV_ENV_UNDO
                ;;
            '') built}
          esac
        fi
        unset __env_root __env_repo
      }
    '';

  # --- [SHELL_RENDERERS] ----------------------------------------------------------------

  rootFunction = ''
    __dev_env_root() {
      __dev_root=$1
      while :; do
        [[ -e "$__dev_root/.git" ]] && return 0
        [[ -n $__dev_root ]] || return 1
        __dev_root=''${__dev_root%/*}
      done
    }
    __dev_default() {
      [[ -z ''${DIRENV_IN_ENVRC-} ]] || _DEV_ENV_DEFAULTS[$1]=$2
      [[ -n ''${!1-} ]] || export "$1=$2"
    }
  '';
  atRoot = lib.replaceStrings [ rootMarker ] [ "\${__dev_root}" ];
  escapeDoubleQuoted = s: atRoot (lib.escape [ "\\" "\"" "$" "`" ] s);
  varKind =
    value:
    {
      "null" = "unset";
      string = "string";
      set = lib.findFirst (k: value ? ${k}) "invalid" [
        "command"
        "default"
        "ifDir"
      ];
    }
    .${builtins.typeOf value} or "invalid";
  varRenderers = {
    unset = name: _: "unset ${name}";
    string = name: value: ''export ${name}="${escapeDoubleQuoted value}"'';
    command =
      name: value:
      let
        cmd = lib.replaceStrings [ rootMarker ] [ ''"$__dev_root"'' ] value.command;
      in
      ''
        __dev_val=''${ ${cmd}; }
        export ${name}="$__dev_val"
        unset __dev_val'';
    default = name: value: ''__dev_default ${name} "${escapeDoubleQuoted value.default}"'';
    ifDir =
      name: value:
      let
        dir = escapeDoubleQuoted value.ifDir;
      in
      ''
        [[ -z ''${DIRENV_IN_ENVRC-} ]] || watch_file "${dir}"
        if [[ -d "${dir}" ]]; then
          export ${name}="${dir}"
        else
          unset ${name}
        fi'';
    invalid = name: _: throw "flake.lib.envs.mkDevEnv: unsupported variable spec for ${name}";
  };
  renderVar = name: value: varRenderers.${varKind value} name value;
  pathRenderers = {
    string = value: ''"${escapeDoubleQuoted value}"'';
    set =
      value:
      if value ? command then
        ''"''${ ${lib.replaceStrings [ rootMarker ] [ ''"$__dev_root"'' ] value.command}; }"''
      else
        throw "flake.lib.envs.mkDevEnv: unsupported path spec";
  };
  renderPathEntry = value: pathRenderers.${builtins.typeOf value} value;

  # --- [BUILDERS] -----------------------------------------------------------------------

  applyOverride = base: patch: base // (if builtins.isFunction patch then patch base else patch);
  resolvePackages = pkgs: extra: if builtins.isFunction extra then extra pkgs else extra;

  mkRustToolchain =
    pkgs: spec:
    let
      rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs.buildPackages;
    in
    {
      path = rustBin.fromRustupToolchainFile;
      set = rustBin.fromRustupToolchain;
    }
    .${builtins.typeOf spec}
    spec;

  mkNakedShell =
    pkgs:
    {
      name,
      packages ? [ ],
      shellHook ? "",
      meta ? { },
      passthru ? { },
    }:
    let
      spec = {
        inherit
          name
          packages
          shellHook
          meta
          passthru
          ;
      };
      bash = lib.getExe pkgs.bashInteractive;
      ln = lib.getExe' pkgs.coreutils "ln";
      rm = lib.getExe' pkgs.coreutils "rm";
      profile = pkgs.buildEnv {
        name = "${name}-env";
        paths = packages;
        pathsToLink = [
          "/bin"
          "/share"
        ];
        ignoreCollisions = true;
      };
      nakedStdenv = pkgs.writeTextFile {
        name = "naked-stdenv";
        destination = "/setup";
        text = ''
          : ''${outputs:=out}
          runHook() { eval "$shellHook"; unset runHook; }
        '';
      };
      fullPassthru = {
        inherit spec;
        withPackages =
          extra:
          mkNakedShell pkgs (
            spec
            // {
              packages = packages ++ resolvePackages pkgs extra;
            }
          );
        overrideEnv = patch: mkNakedShell pkgs (applyOverride spec patch);
      }
      // passthru
      // {
        inherit profile;
        tools = profile;
      };
    in
    (builtins.derivation {
      inherit name;
      inherit (pkgs.stdenv.hostPlatform) system;
      builder = bash;
      args = [
        "-ec"
        "${ln} -s ${profile} $out; exit 0"
      ];
      stdenv = nakedStdenv;
      shellHook = ''
        if [[ -z ''${DIRENV_IN_ENVRC-} ]]; then
          if [[ -n ''${NIX_BUILD_TOP-} && $NIX_BUILD_TOP == */nix-shell.* ]]; then
            _dev_tmp=''${NIX_BUILD_TOP%/*}
            _dev_tmp=''${_dev_tmp%/}
            [[ ! -d $NIX_BUILD_TOP ]] || ${rm} -rf "$NIX_BUILD_TOP"
            unset NIX_BUILD_TOP TEMP TEMPDIR TMP
            if [[ -n $_dev_tmp && -d $_dev_tmp ]]; then export TMPDIR="$_dev_tmp"; else unset TMPDIR; fi
            unset _dev_tmp
          else
            unset NIX_BUILD_TOP TEMP TEMPDIR TMP
          fi
          [[ ''${SHELL-} != /noshell && ''${SHELL-} != /sbin/nologin ]] || export SHELL=${lib.escapeShellArg bash}
        fi
        unset NIX_BUILD_CORES NIX_STORE builder name out shellHook stdenv system dontAddDisableDepTrack outputs
        PATH="''${PATH:+:$PATH:}"
        PATH=''${PATH//:\/path-not-set:/:}
        PATH=''${PATH#:}
        PATH=''${PATH%:}
        export PATH="${profile}/bin''${PATH:+:$PATH}"
        ${shellHook}
      '';
    })
    // {
      inherit meta;
      passthru = fullPassthru;
    }
    // fullPassthru;

  mkDevEnv =
    pkgs:
    {
      name,
      packages ? [ ],
      nativeLibs ? [ ],
      rust ? null,
      path ? [ ],
      variables ? { },
      watchFiles ? [ ],
      setup ? [ ],
      extraShellHook ? "",
      meta ? { },
      passthru ? { },
    }:
    let
      spec = {
        inherit
          name
          packages
          nativeLibs
          rust
          path
          variables
          watchFiles
          setup
          extraShellHook
          meta
          passthru
          ;
      };
      nativePrefix =
        if nativeLibs == [ ] then
          null
        else
          pkgs.symlinkJoin {
            name = "${name}-native-prefix";
            paths = lib.unique (
              lib.concatMap (p: [
                (lib.getLib p)
                (lib.getDev p)
              ]) nativeLibs
            );
          };
      rustPackages = lib.optional (rust != null) (mkRustToolchain pkgs rust);
      allPackages = packages ++ rustPackages;
      pathPrefix = lib.concatStringsSep ":" (map renderPathEntry path);
      watchScript = lib.optionalString (watchFiles != [ ]) ''
        if [[ -n ''${DIRENV_IN_ENVRC-} ]]; then
          watch_file ${
            lib.concatMapStringsSep " " (f: ''"${escapeDoubleQuoted "${rootMarker}/${f}"}"'') (
              lib.unique watchFiles
            )
          }
        fi
      '';
      varScript = lib.concatLines (lib.mapAttrsToList renderVar variables);
      setupApp =
        if setup == [ ] then
          null
        else
          pkgs.writeShellApplication {
            name = "${name}-setup";
            runtimeInputs = allPackages;
            text = ''
              ${rootFunction}
              __dev_env_root "$PWD" || __dev_root=$PWD
              ${varScript}
              ${lib.optionalString (path != [ ]) ''export PATH=${pathPrefix}:"$PATH"''}
              _run_step() {
                case $1 in
                  ${lib.concatMapStrings (step: ''
                    ${lib.escapeShellArg step.name})
                      (cd "${escapeDoubleQuoted "${rootMarker}/${step.dir or "."}"}" && ${atRoot step.run})
                      ;;
                  '') setup}
                  *) printf 'setup: unknown step %s\n' "$1" >&2; exit 2 ;;
                esac
              }
              if (( $# == 0 )); then
                set -- ${lib.escapeShellArgs (map (step: step.name) setup)}
              fi
              for _step in "$@"; do
                _run_step "$_step"
              done
            '';
            meta.description = "Idempotent workspace setup for ${name}";
          };
      shellHook = ''
        ${rootFunction}
        __dev_env_root "$PWD" || __dev_root=$PWD
        ${watchScript}
        ${varScript}
        ${lib.optionalString (path != [ ]) ''export PATH=${pathPrefix}:"$PATH"''}
        ${extraShellHook}
        unset __dev_root
        unset -f __dev_env_root __dev_default
      '';
    in
    mkNakedShell pkgs {
      inherit name shellHook meta;
      packages = allPackages ++ lib.optional (setupApp != null) setupApp;
      passthru = passthru // {
        inherit spec nativePrefix;
        setup = setupApp;
        withPackages =
          extra:
          mkDevEnv pkgs (
            spec
            // {
              packages = packages ++ resolvePackages pkgs extra;
            }
          );
        overrideEnv = patch: mkDevEnv pkgs (applyOverride spec patch);
      };
    };

  composeEnvSlices =
    pkgs: name: slices:
    let
      combined =
        lib.foldl'
          (acc: s: {
            packages = acc.packages ++ (s.packages or [ ]);
            nativeLibs = acc.nativeLibs ++ (s.nativeLibs or [ ]);
            rust = if (s.rust or null) != null then s.rust else acc.rust;
            path = (s.path or [ ]) ++ acc.path;
            variables = acc.variables // (s.variables or { });
            watchFiles = acc.watchFiles ++ (s.watchFiles or [ ]);
            setup = acc.setup ++ (s.setup or [ ]);
            extraShellHook = lib.concatStringsSep "\n" (
              lib.filter (x: x != "") [
                acc.extraShellHook
                (s.extraShellHook or "")
              ]
            );
          })
          {
            packages = [ ];
            nativeLibs = [ ];
            rust = null;
            path = [ ];
            variables = { };
            watchFiles = [ ];
            setup = [ ];
            extraShellHook = "";
          }
          slices;
    in
    mkDevEnv pkgs (combined // { inherit name; });

  mkCiReproApp =
    pkgs:
    pkgs.writeShellApplication {
      name = "ci-repro";
      text = ''
        slice=''${1:?usage: ci-repro <devShell-attr> [--] <command...>}
        shift
        [[ ''${1-} != -- ]] || shift
        exec nix develop --ignore-env \
          -k HOME -k USER -k TERM -k TMPDIR \
          -k XDG_CACHE_HOME -k XDG_CONFIG_HOME -k XDG_DATA_HOME -k XDG_STATE_HOME \
          -k NIX_SSL_CERT_FILE -k SSL_CERT_FILE \
          -s IN_NIX_SHELL pure \
          -s DIRENV_DISABLE 1 \
          -s CI true \
          ".#$slice" --command "$@"
      '';
    };

  # --- [FLAKE_MODULE] -------------------------------------------------------------------

  normalizeShellSpec =
    v:
    if builtins.isList v then
      {
        slices = v;
        systems = null;
      }
    else
      v;
  shellActiveOn = s: spec: spec.systems == null || lib.elem s spec.systems;

  envsFlakeModule =
    { flake-parts-lib, ... }:
    {
      key = "platform:flakeModules.envs";
      options.perSystem = flake-parts-lib.mkPerSystemOption (
        {
          config,
          pkgs,
          system,
          ...
        }:
        let
          sliceNameType = types.enum (lib.attrNames config.devEnvs.slices);
          shellSpecType = types.either (types.listOf sliceNameType) (
            types.submodule {
              options = {
                slices = mkOption { type = types.listOf sliceNameType; };
                systems = mkOption {
                  type = types.nullOr (types.listOf types.str);
                  default = null;
                };
              };
            }
          );
        in
        {
          options.devEnvs = {
            slices = mkOption {
              type = types.lazyAttrsOf (types.attrsOf types.anything);
              default = { };
            };
            shells = mkOption {
              type = types.lazyAttrsOf shellSpecType;
              default = { };
            };
            enableCiRepro = mkOption {
              type = types.bool;
              default = true;
            };
            enableCheck = mkOption {
              type = types.bool;
              default = true;
            };
          };
          config =
            let
              activeSpecs =
                config.devEnvs.shells
                |> lib.mapAttrs (_: normalizeShellSpec)
                |> lib.filterAttrs (_: shellActiveOn system);
              built = lib.mapAttrs (
                name: spec: composeEnvSlices pkgs name (map (s: config.devEnvs.slices.${s}) spec.slices)
              ) activeSpecs;
              setupApps =
                built
                |> lib.filterAttrs (_: env: (env.setup or null) != null)
                |> lib.concatMapAttrs (
                  name: env:
                  let
                    app = {
                      program = env.setup;
                      meta.description = "Idempotent workspace setup for ${name}";
                    };
                  in
                  { "${name}-setup" = app; } // lib.optionalAttrs (name == "default") { setup = app; }
                );
            in
            {
              devShells = built;
              apps =
                setupApps
                // lib.optionalAttrs (config.devEnvs.enableCiRepro && built != { }) {
                  ci-repro = {
                    program = mkCiReproApp pkgs;
                    meta.description = "Run a command inside a pure CI-isolated devShell";
                  };
                };
              checks = lib.optionalAttrs (config.devEnvs.enableCheck && built != { }) {
                devShells = pkgs.writeText "devshells-${system}.json" (
                  builtins.toJSON (lib.mapAttrs (_: drv: builtins.unsafeDiscardStringContext drv.drvPath) built)
                );
              };
            };
        }
      );
    };

  declaredShells = {
    default = [ "default" ];
    zellij-statusbar = [ "zellij-statusbar" ];
  };
in
{
  imports = [ envsFlakeModule ];

  # --- [OPTIONS] ------------------------------------------------------------------------

  # Retained solely as hook data for mkEnvHook (emits zero devShells); retired atomically in Phase 08
  options.local = {
    envs = mkOption {
      type = types.attrsOf envType;
      default = { };
    };
    devShells = mkOption {
      type = types.attrsOf (types.listOf types.str);
      readOnly = true;
      default = lib.genAttrs config.systems (
        s: lib.attrNames (lib.filterAttrs (_: v: shellActiveOn s (normalizeShellSpec v)) declaredShells)
      );
    };
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit mkEnvHook mkRustToolchain; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.local.envs.zellij-statusbar = {
    repository = lib.head (lib.unique (lib.mapAttrsToList (_: user: user.flakeRepository) users));
    subpaths = [ "packages/zellij-statusbar" ];
    activate = true;
    rust = ../../../packages/zellij-statusbar/rust-toolchain.toml;
    packages = pkgs: [ pkgs.wasmtime ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.flakeModules.envs = envsFlakeModule;

  config.flake.lib.envs = {
    inherit
      composeEnvSlices
      mkCiReproApp
      mkDevEnv
      mkNakedShell
      mkRustToolchain
      ;
  };

  config.perSystem =
    { pkgs, ... }:
    {
      devEnvs = {
        enableCiRepro = false;
        slices = {
          # SDK-clean lint/inspect slice (~568 MiB); formatting runs via `nix fmt` without pulling rustfmt/rustc/apple-sdk
          default.packages = [
            pkgs.jactionlint
            pkgs.jq
            pkgs.luajitPackages.luacheck
            pkgs.nix-diff
            pkgs.nix-tree
            pkgs.nixpkgs-hammering
            pkgs.shellcheck
            pkgs.ty
            pkgs.zizmor
          ];
          zellij-statusbar = {
            rust = ../../../packages/zellij-statusbar/rust-toolchain.toml;
            packages = [ pkgs.wasmtime ];
            watchFiles = [ "packages/zellij-statusbar/rust-toolchain.toml" ];
          };
        };
        shells = declaredShells;
      };
      local.apps.install-hooks = pkgs.writeShellApplication {
        name = "install-hooks";
        runtimeInputs = [
          pkgs.coreutils
          pkgs.git
        ];
        text = ''
          hook=$(git rev-parse --git-path hooks/pre-commit)
          mkdir -p "''${hook%/*}"
          cat >"$hook" <<'HOOK'
          #!/usr/bin/env bash
          set -euo pipefail
          nix fmt -- --ci
          if git diff --cached --name-only -- .github | grep -q .; then
            jactionlint --profile pedantic --strict-exit --no-online
            zizmor --offline --min-severity medium .github
          fi
          HOOK
          chmod +x "$hook"
        '';
        meta.description = "Install worktree-safe pre-commit hooks for formatting and GitHub Actions linting";
      };
    };
}
