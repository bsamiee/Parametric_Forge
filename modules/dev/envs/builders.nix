{
  config,
  inputs,
  lib,
  ...
}:
let
  inherit (lib) mkOption types;
  rootMarker = "@root@";
  nativeMarker = "@native@";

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
  expandNativeStr =
    nativePrefix: s:
    if lib.hasInfix nativeMarker s then
      if nativePrefix == null then
        throw "flake.lib.envs.mkDevEnv: ${nativeMarker} requires non-empty nativeLibs"
      else
        lib.replaceStrings [ nativeMarker ] [ "${nativePrefix}" ] s
    else
      s;
  expandNativeVal =
    nativePrefix: value:
    let
      sub = expandNativeStr nativePrefix;
    in
    {
      "null" = value;
      string = sub value;
      set = lib.mapAttrs (_: v: if builtins.isString v then sub v else v) value;
    }
    .${builtins.typeOf value} or value;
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

  mkDotnetSdk = pkgs: pkgs.local.dotnet-sdk;

  mkNativePrefix =
    pkgs: libs:
    let
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      devLibs = lib.concatMap (p: [
        (lib.getLib p)
        (lib.getDev p)
      ]) libs;
      runtimeOnly = lib.optionals isLinux [
        (lib.getLib pkgs.stdenv.cc.cc)
        (lib.getLib pkgs.zlib)
      ];
      prefix = pkgs.symlinkJoin {
        name = "native-prefix";
        paths = lib.unique (devLibs ++ runtimeOnly);
      };
      configTools = pkgs.runCommandLocal "native-config-tools" { } ''
        shopt -s nullglob
        mkdir -p "$out/bin"
        for f in ${prefix}/bin/*-config; do
          [[ ! -x $f ]] || ln -s "$f" "$out/bin/"
        done
      '';
    in
    {
      inherit prefix configTools;
      packages = [ configTools ];
      # Compile/link-time vars only; runtime loader vars are scoped to wrapped Python binaries
      variables = {
        CMAKE_PREFIX_PATH = "${prefix}";
        CPATH = "${prefix}/include";
        LDFLAGS = "-L${prefix}/lib -Wl,-rpath,${prefix}/lib";
        PKG_CONFIG_PATH = "${prefix}/lib/pkgconfig:${prefix}/share/pkgconfig";
      };
    };

  mkPythonPair =
    pkgs:
    {
      primary,
      secondary ? [ ],
      nativePrefix ? null,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      loaderArgs =
        if isDarwin then
          [
            "--prefix"
            "DYLD_FALLBACK_LIBRARY_PATH"
            ":"
            "${nativePrefix}/lib"
            "--suffix"
            "DYLD_FALLBACK_LIBRARY_PATH"
            ":"
            "/usr/local/lib:/lib:/usr/lib"
          ]
        else
          [
            "--prefix"
            "LD_LIBRARY_PATH"
            ":"
            "${nativePrefix}/lib"
          ];
      wrapPy =
        py:
        if nativePrefix == null then
          py
        else
          py.buildEnv.override { makeWrapperArgs = map lib.escapeShellArg loaderArgs; };
      versionedOnly =
        py:
        let
          wrapped = wrapPy py;
        in
        pkgs.runCommandLocal "python-${py.pythonVersion}-versioned" { } ''
          mkdir -p "$out/bin"
          ln -s "${wrapped}/bin/python${py.pythonVersion}" "$out/bin/python${py.pythonVersion}"
        '';
    in
    {
      packages = [ (wrapPy primary) ] ++ map versionedOnly secondary;
      variables = {
        UV_PYTHON_PREFERENCE = "only-system";
        UV_PYTHON_DOWNLOADS = "never";
        UV_PYTHON = null;
      };
    };

  mkRustToolchain =
    pkgs: spec:
    let
      rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs.buildPackages;
    in
    (
      {
        path = rustBin.fromRustupToolchainFile;
        set = rustBin.fromRustupToolchain;
      }
      .${builtins.typeOf spec}
      spec
    ).override
      {
        enableLibsecret = false;
      };

  mkRustToolchains =
    pkgs: spec:
    let
      hostTriple = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      specs = if builtins.isAttrs spec && spec ? default then spec else { default = spec; };
      readSpec =
        s:
        {
          path =
            p:
            let
              content = builtins.readFile p;
              legacy = builtins.match "([^\r\n]+)\r?\n?" content;
            in
            if legacy != null then { channel = builtins.head legacy; } else (fromTOML content).toolchain;
          set = lib.id;
        }
        .${builtins.typeOf s}
        s;
      parsed = lib.mapAttrs (_: readSpec) specs;
      toolchains = lib.mapAttrs (_: mkRustToolchain pkgs) specs;
      channels = lib.mapAttrs (_: p: "${p.channel}-${hostTriple}") parsed;
      aliases = [ "default" ] ++ lib.remove "default" (lib.attrNames specs);
      extras = removeAttrs toolchains [ "default" ];
      hasComponent =
        comp: p:
        let
          profile = p.profile or "default";
        in
        profile == "complete"
        || (
          profile == "default"
          && lib.elem comp [
            "clippy"
            "rustfmt"
          ]
        )
        || lib.elem comp (p.components or [ ]);
      profileComponents = {
        minimal = [
          "rustc"
          "cargo"
          "rust-std"
        ];
        default = [
          "rustc"
          "cargo"
          "rust-std"
          "clippy"
          "rustfmt"
        ];
        complete = [
          "rustc"
          "cargo"
          "rust-std"
          "clippy"
          "rustfmt"
          "rust-src"
          "rust-analyzer"
          "llvm-tools"
          "miri"
        ];
      };
      formatComponent =
        c: if c == "rust-src" then "${c} (installed)" else "${c}-${hostTriple} (installed)";
      componentsOf =
        p:
        lib.concatMapStringsSep "\n" formatComponent (
          lib.unique (
            (profileComponents.${p.profile or "default"} or profileComponents.default) ++ (p.components or [ ])
          )
        );
      keyMap = lib.listToAttrs (
        lib.concatMap (
          alias:
          let
            val = {
              dir = "${toolchains.${alias}}";
              name = channels.${alias};
              components = componentsOf parsed.${alias};
            };
          in
          map (k: lib.nameValuePair k val) (
            lib.unique [
              alias
              parsed.${alias}.channel
              channels.${alias}
            ]
          )
        ) aliases
      );
      rustupFacade = pkgs.writeShellApplication {
        name = "rustup";
        text = ''
          shopt -s array_expand_once
          declare -Ar _tc_dir=(
            ${lib.concatMapAttrsStringSep "\n            " (
              k: v: "[${lib.escapeShellArg k}]=${lib.escapeShellArg v.dir}"
            ) keyMap}
          )
          declare -Ar _tc_name=(
            ${lib.concatMapAttrsStringSep "\n            " (
              k: v: "[${lib.escapeShellArg k}]=${lib.escapeShellArg v.name}"
            ) keyMap}
          )
          declare -Ar _tc_components=(
            ${lib.concatMapAttrsStringSep "\n            " (
              k: v: "[${lib.escapeShellArg k}]=${lib.escapeShellArg v.components}"
            ) keyMap}
          )
          declare -ar _tc_order=(${lib.escapeShellArgs aliases})
          tc_key=''${RUSTUP_TOOLCHAIN:-default}
          tc_source=default
          [[ -z ''${RUSTUP_TOOLCHAIN-} ]] || tc_source="environment override by RUSTUP_TOOLCHAIN"
          if [[ ''${1-} == +* ]]; then
            tc_key=''${1#+}
            tc_source="overridden by +toolchain on the command line"
            shift
          fi
          case ''${1-} in
            show)
              case ''${2-} in
                active-toolchain)
                  name=''${_tc_name[$tc_key]:-}
                  [[ -n $name ]] || { printf 'rustup facade: unknown toolchain %s\n' "$tc_key" >&2; exit 1; }
                  printf '%s (%s)\n' "$name" "$tc_source"
                  ;;
                home) printf '%s\n' "''${RUSTUP_HOME:-$HOME/.rustup}" ;;
                *) printf 'rustup facade: unsupported show subcommand: %s\n' "''${2-}" >&2; exit 2 ;;
              esac
              ;;
            toolchain)
              case ''${2-} in
                list)
                  shift 2
                  quiet=0 verbose=0
                  for arg in "$@"; do
                    case $arg in
                      -q | --quiet) quiet=1 ;;
                      -v | --verbose) verbose=1 ;;
                      *) ;;
                    esac
                  done
                  for k in "''${_tc_order[@]}"; do
                    name=''${_tc_name[$k]}
                    if ((quiet)); then
                      printf '%s\n' "$name"
                    elif ((verbose)); then
                      suffix=""
                      [[ $k != default ]] || suffix=" (default)"
                      printf '%s%s\t%s\n' "$name" "$suffix" "''${_tc_dir[$k]}"
                    elif [[ $k == default ]]; then
                      printf '%s (default)\n' "$name"
                    else
                      printf '%s\n' "$name"
                    fi
                  done
                  ;;
                *) printf 'rustup facade: mutations disabled (edit rust-toolchain.toml)\n' >&2; exit 2 ;;
              esac
              ;;
            component)
              case ''${2-} in
                list)
                  shift 2
                  while (($#)); do
                    case $1 in
                      --installed) ;;
                      --toolchain) shift; tc_key=''${1:?missing toolchain} ;;
                      --toolchain=*) tc_key=''${1#--toolchain=} ;;
                      -*) printf 'rustup facade: unsupported component list option: %s\n' "$1" >&2; exit 2 ;;
                      *) ;;
                    esac
                    shift
                  done
                  comps=''${_tc_components[$tc_key]:-}
                  [[ -n $comps ]] || { printf 'rustup facade: unknown toolchain %s\n' "$tc_key" >&2; exit 1; }
                  printf '%s\n' "$comps"
                  ;;
                *) printf 'rustup facade: mutations disabled (edit rust-toolchain.toml)\n' >&2; exit 2 ;;
              esac
              ;;
            which)
              shift
              bin=""
              while (($#)); do
                case $1 in
                  --toolchain) shift; tc_key=''${1:?missing toolchain} ;;
                  --toolchain=*) tc_key=''${1#--toolchain=} ;;
                  -*) printf 'rustup facade: unsupported which option: %s\n' "$1" >&2; exit 2 ;;
                  *) bin=$1 ;;
                esac
                shift
              done
              dir=''${_tc_dir[$tc_key]:-}
              [[ -n $bin && -n $dir && -x "$dir/bin/$bin" ]] || {
                printf 'rustup facade: %s not found in %s\n' "''${bin:-<empty>}" "$tc_key" >&2
                exit 1
              }
              printf '%s/bin/%s\n' "$dir" "$bin"
              ;;
            run)
              shift
              [[ ''${1-} != --install ]] || shift
              tc_key=''${1:?missing toolchain}
              shift
              dir=''${_tc_dir[$tc_key]:-}
              [[ -n $dir ]] || { printf 'rustup facade: unknown toolchain %s\n' "$tc_key" >&2; exit 1; }
              export RUSTUP_TOOLCHAIN="''${_tc_name[$tc_key]}" PATH="$dir/bin:$PATH"
              exec "$@"
              ;;
            --version | -V) printf 'rustup 1.28.2 (nix-facade)\n' ;;
            *) printf 'rustup facade: read-only Nix toolchain (refused: %s)\n' "$*" >&2; exit 2 ;;
          esac
        '';
      };
      extraVars = lib.concatMapAttrs (
        alias: drv:
        let
          upper = lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] alias);
        in
        {
          "RUSTC_${upper}" = "${drv}/bin/rustc";
        }
        // lib.optionalAttrs (hasComponent "clippy" parsed.${alias}) {
          "CLIPPY_DRIVER_${upper}" = "${drv}/bin/clippy-driver";
        }
      ) extras;
    in
    {
      packages = [
        toolchains.default
        rustupFacade
      ];
      variables = {
        RUST_SRC_PATH =
          if hasComponent "rust-src" parsed.default then
            "${toolchains.default}/lib/rustlib/src/rust/library"
          else
            null;
      }
      // extraVars;
      inherit toolchains rustupFacade;
    };

  fetchRustcSource =
    pkgs:
    { date, hash }:
    pkgs.stdenvNoCC.mkDerivation {
      pname = "rustc-nightly-src";
      version = date;
      src = pkgs.fetchurl {
        url = "https://static.rust-lang.org/dist/${date}/rustc-nightly-src.tar.xz";
        inherit hash;
      };
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;
      installPhase = ''
        mkdir -p "$out"
        cp -a . "$out/"
        rm -rf "$out/src/llvm-project"
      '';
    };

  mkTreeSitterGrammars =
    pkgs:
    {
      name ? "ast-grep-grammars",
      prebuilt ? { },
      custom ? { },
      nodejs ? pkgs.nodejs_27,
    }:
    pkgs.runCommand name
      {
        nativeBuildInputs = lib.optionals (custom != { }) [
          pkgs.tree-sitter
          nodejs
          pkgs.stdenv.cc
        ];
      }
      ''
        export HOME="$TMPDIR"
        mkdir -p "$out/share/ast-grep"
        ${lib.concatMapAttrsStringSep "\n" (
          lang: drv: ''ln -s ${lib.escapeShellArg "${drv}/parser"} "$out/share/ast-grep/${lang}.so"''
        ) prebuilt}
        ${lib.concatMapAttrsStringSep "\n" (lang: spec: ''
          work="$TMPDIR/ts-${lang}"
          cp -r ${spec.src} "$work"
          chmod -R u+w "$work"
          (
            cd "$work"
            ${lib.optionalString (spec ? grammarJs) ''
              tree-sitter generate -o src ${lib.escapeShellArg spec.grammarJs}
            ''}
            tree-sitter build -o "$out/share/ast-grep/${lang}.so" .
          )
        '') custom}
      '';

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
      python ? null,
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
          python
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
      native = lib.optionalAttrs (nativeLibs != [ ]) (mkNativePrefix pkgs nativeLibs);
      nativePrefix = native.prefix or null;
      pythonResult =
        if python == null then
          {
            packages = [ ];
            variables = { };
          }
        else
          mkPythonPair pkgs (
            python
            // {
              nativePrefix = python.nativePrefix or nativePrefix;
            }
          );
      rustResult =
        if rust == null then
          {
            packages = [ ];
            variables = { };
          }
        else
          mkRustToolchains pkgs rust;
      allPackages = packages ++ (native.packages or [ ]) ++ pythonResult.packages ++ rustResult.packages;
      mergedVars =
        (native.variables or { })
        // pythonResult.variables
        // rustResult.variables
        // (lib.mapAttrs (_: expandNativeVal nativePrefix) variables);
      expandedPath = map (expandNativeVal nativePrefix) path;
      pathPrefix = lib.concatStringsSep ":" (map renderPathEntry expandedPath);
      watchScript = lib.optionalString (watchFiles != [ ]) ''
        if [[ -n ''${DIRENV_IN_ENVRC-} ]]; then
          watch_file ${
            lib.concatMapStringsSep " " (f: ''"${escapeDoubleQuoted "${rootMarker}/${f}"}"'') (
              lib.unique watchFiles
            )
          }
        fi
      '';
      varScript = lib.concatLines (lib.mapAttrsToList renderVar mergedVars);
      mergeSetupStep =
        prev: next:
        if prev ? steps && next ? steps then
          prev // next // { steps = lib.unique (prev.steps ++ next.steps); }
        else
          next;
      uniqueSetup =
        let
          byName = lib.foldl' (
            acc: s:
            acc
            // {
              ${s.name} = if acc ? ${s.name} then mergeSetupStep acc.${s.name} s else s;
            }
          ) { } setup;
        in
        map (n: byName.${n}) (lib.unique (map (s: s.name) setup));
      defaultSteps = lib.filter (s: !(s ? steps)) uniqueSetup;
      setupApp =
        if uniqueSetup == [ ] then
          null
        else
          pkgs.writeShellApplication {
            name = "${name}-setup";
            runtimeInputs = allPackages;
            text = ''
              ${rootFunction}
              __dev_env_root "$PWD" || __dev_root=$PWD
              ${varScript}
              ${lib.optionalString (expandedPath != [ ]) ''export PATH=${pathPrefix}:"$PATH"''}
              _run_step() {
                case $1 in
                  ${lib.concatMapStrings (
                    step:
                    if step ? steps then
                      ''
                        ${lib.escapeShellArg step.name})
                          ${
                            if step.steps == [ ] then
                              ":"
                            else
                              lib.concatMapStringsSep "\n          " (sub: "_run_step ${lib.escapeShellArg sub}") step.steps
                          }
                          ;;
                      ''
                    else
                      ''
                        ${lib.escapeShellArg step.name})
                          (cd "${escapeDoubleQuoted "${rootMarker}/${step.dir or "."}"}" && ${atRoot (expandNativeStr nativePrefix step.run)})
                          ;;
                      ''
                  ) uniqueSetup}
                  *) printf 'setup: unknown step %s\n' "$1" >&2; exit 2 ;;
                esac
              }
              if (( $# == 0 )); then
                set -- ${lib.escapeShellArgs (map (step: step.name) defaultSteps)}
              fi
              for _step in "$@"; do
                _run_step "$_step"
              done
            '';
          };
      shellHook = ''
        ${rootFunction}
        __dev_env_root "$PWD" || __dev_root=$PWD
        ${watchScript}
        ${varScript}
        ${lib.optionalString (expandedPath != [ ]) ''export PATH=${pathPrefix}:"$PATH"''}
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
      mergePython =
        a: b:
        if b == null then
          a
        else if a != null && !(b ? primary) then
          a // b // { secondary = lib.unique ((a.secondary or [ ]) ++ (b.secondary or [ ])); }
        else
          b;
      mergeRust =
        a: b:
        if b == null then
          a
        else if a != null && builtins.isAttrs a && builtins.isAttrs b && a ? default && b ? default then
          a // b
        else
          b;
      combined =
        lib.foldl'
          (acc: s: {
            packages = acc.packages ++ (s.packages or [ ]);
            nativeLibs = acc.nativeLibs ++ (s.nativeLibs or [ ]);
            python = mergePython acc.python (s.python or null);
            rust = mergeRust acc.rust (s.rust or null);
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
            python = null;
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

  fromManifests =
    pkgs: rootDir:
    let
      readIf =
        name:
        let
          p = rootDir + "/${name}";
        in
        if builtins.pathExists p then p else null;
      rustFile = readIf "rust-toolchain.toml";
      pyprojectFile = readIf "pyproject.toml";
      uvLockFile = readIf "uv.lock";
      pkgJsonFile = readIf "package.json";
      globalJsonFile = readIf "global.json";
      goModFile = readIf "go.mod";
      cmakePresetsFile = readIf "CMakePresets.json";

      pyprojectSpec =
        if pyprojectFile == null then
          null
        else
          let
            pp = fromTOML (builtins.readFile pyprojectFile);
            reqPy = pp.project.requires-python or null;
            pep = inputs.pyproject-nix.lib.pep440;
            matched =
              if reqPy == null then
                pkgs.python315
              else
                let
                  matching = inputs.pyproject-nix.lib.util.filterPythonInterpreters {
                    requires-python = pep.parseVersionConds reqPy;
                    inherit (pkgs) pythonInterpreters;
                  };
                  # Filter out prerelease Nix python builds (e.g. python316 = 3.16.0a1)
                  stable = lib.filter (
                    py:
                    let
                      parsed = pep.parseVersion py.version;
                    in
                    (parsed.pre or null) == null && (parsed.dev or null) == null
                  ) matching;
                in
                if stable == [ ] then pkgs.python315 else lib.last stable;
          in
          {
            python.primary = matched;
            packages = [ pkgs.uv ];
          };

      nodeSpec =
        if pkgJsonFile == null then
          null
        else
          let
            pj = builtins.fromJSON (builtins.readFile pkgJsonFile);
            nodeConstraint = pj.engines.node or "";
            pkgMgr = pj.packageManager or "";
            hasPnpm = lib.hasPrefix "pnpm@" pkgMgr;
            wantsNode27 =
              nodeConstraint == "" || lib.hasInfix ">=27" nodeConstraint || lib.hasInfix "27." nodeConstraint;
            nodePkg = if wantsNode27 then pkgs.nodejs_27 else pkgs.nodejs_24;
          in
          {
            packages =
              lib.optional (nodeConstraint != "" || hasPnpm) nodePkg ++ lib.optional hasPnpm pkgs.local.pnpm;
            variables = lib.optionalAttrs hasPnpm {
              pnpm_config_manage_package_manager_versions = "false";
            };
          };

      watchFiles =
        lib.optional (rustFile != null) "rust-toolchain.toml"
        ++ lib.optional (pyprojectFile != null) "pyproject.toml"
        ++ lib.optional (uvLockFile != null) "uv.lock"
        ++ lib.optional (pkgJsonFile != null) "package.json"
        ++ lib.optional (globalJsonFile != null) "global.json"
        ++ lib.optional (goModFile != null) "go.mod"
        ++ lib.optional (cmakePresetsFile != null) "CMakePresets.json";
    in
    {
      inherit watchFiles;
      rust = rustFile;
      python = if pyprojectSpec != null then pyprojectSpec.python else null;
      packages =
        (if pyprojectSpec != null then pyprojectSpec.packages else [ ])
        ++ (if nodeSpec != null then nodeSpec.packages else [ ])
        ++ lib.optional (globalJsonFile != null) (mkDotnetSdk pkgs)
        ++ lib.optional (goModFile != null) pkgs.go
        ++ lib.optionals (cmakePresetsFile != null) [
          pkgs.cmake
          pkgs.ninja
        ];
      variables = if nodeSpec != null then nodeSpec.variables else { };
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
    { config, flake-parts-lib, ... }:
    let
      topConfig = config;
    in
    {
      key = "platform:flakeModules.envs";
      imports = [
        {
          key = "platform:options.flake.lib";
          options.flake.lib = mkOption {
            type = types.lazyAttrsOf types.raw;
            default = { };
          };
        }
      ];
      options.devEnvs = {
        routes = mkOption {
          type = types.attrsOf (types.listOf types.str);
          default = { };
        };
        routeWatches = mkOption {
          type = types.listOf types.str;
          default = [ ];
        };
      };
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
                  {
                    "${name}-setup" = app;
                  }
                  // lib.optionalAttrs (name == "default") {
                    setup = app;
                  }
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
      config.flake.lib.devEnvRoutes = {
        inherit (topConfig.devEnvs) routes;
        route_watches = topConfig.devEnvs.routeWatches;
      };
    };

  declaredShells = {
    default = [ "default" ];
    zellij-statusbar = [ "zellij-statusbar" ];
  };
in
{
  imports = [ envsFlakeModule ];

  # --- [OPTIONS] ------------------------------------------------------------------------

  options.local.devShells = mkOption {
    type = types.attrsOf (types.listOf types.str);
    readOnly = true;
    default = lib.genAttrs config.systems (
      s: lib.attrNames (lib.filterAttrs (_: v: shellActiveOn s (normalizeShellSpec v)) declaredShells)
    );
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit mkRustToolchain; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.devEnvs.routes = {
    zellij-statusbar = [ "packages/zellij-statusbar" ];
    default = [ "." ];
  };

  # --- [OUTPUTS] ------------------------------------------------------------------------

  config.flake.flakeModules.envs = envsFlakeModule;

  config.flake.lib.envs = {
    inherit
      composeEnvSlices
      fetchRustcSource
      fromManifests
      mkCiReproApp
      mkDevEnv
      mkDotnetSdk
      mkNakedShell
      mkNativePrefix
      mkPythonPair
      mkRustToolchain
      mkRustToolchains
      mkTreeSitterGrammars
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
