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

  locateRoot = ''
    __dev_env_root() {
      __dev_root=$1
      while [[ "$__dev_root" != / ]]; do
        [[ -f "$__dev_root/flake.nix" && -f "$__dev_root/flake.lock" ]] && return 0
        __dev_root=''${__dev_root%/*}
        __dev_root=''${__dev_root:-/}
      done
      [[ -f /flake.nix && -f /flake.lock ]]
    }
    __dev_cwd=$(pwd -P) || exit "$?"
    __dev_env_root "$__dev_cwd" || __dev_root=$__dev_cwd
    unset __dev_cwd
    unset -f __dev_env_root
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
      string = sub value;
      set = lib.mapAttrs (_: v: if builtins.isString v then sub v else v) value;
    }
    .${builtins.typeOf value} or value;
  escapeDoubleQuoted = s: atRoot (lib.escape [ "\\" "\"" "$" "`" ] s);
  runAtRoot = target: command: ''
    ${target}=$(
      cd -- "''${__dev_root}" || exit "$?"
      ${lib.replaceStrings [ rootMarker ] [ ''"''${__dev_root}"'' ] command}
    ) || exit "$?"
  '';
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
    command = name: value: ''
      ${runAtRoot "__dev_val" value.command}
      export ${name}="''${__dev_val}"
      unset __dev_val'';
    default = name: value: ''[[ -v ${name} ]] || export ${name}="${escapeDoubleQuoted value.default}"'';
    ifDir =
      name: value:
      let
        dir = escapeDoubleQuoted (
          if lib.hasPrefix "/" value.ifDir || lib.hasPrefix rootMarker value.ifDir then
            value.ifDir
          else
            "${rootMarker}/${value.ifDir}"
        );
      in
      ''
        if [[ -d "${dir}" ]]; then
          export ${name}="${dir}"
        else
          unset ${name}
        fi'';
    invalid = name: _: throw "flake.lib.envs.mkDevEnv: unsupported variable spec for ${name}";
  };
  renderVar = name: value: varRenderers.${varKind value} name value;
  pinHostPath = ''
    if [[ -n ''${FLAKENV_PATH_PRIORITY-} ]]; then
      __dev_path=":''${PATH-}:"
      IFS=: read -ra __dev_priority <<<"''${FLAKENV_PATH_PRIORITY}"
      for __dev_entry in "''${__dev_priority[@]}"; do
        while [[ "''${__dev_path}" == *":''${__dev_entry}:"* ]]; do
          __dev_path=''${__dev_path//":''${__dev_entry}:"/:}
        done
      done
      __dev_path=''${__dev_path#:}
      __dev_path=''${__dev_path%:}
      export PATH="''${FLAKENV_PATH_PRIORITY}''${__dev_path:+:''${__dev_path}}"
      unset __dev_path __dev_entry __dev_priority
    fi
  '';

  # --- [BUILDERS] -----------------------------------------------------------------------

  envOverrides = pkgs: build: spec: {
    inherit spec;
    withPackages =
      extra:
      build (
        spec // { packages = spec.packages ++ (if builtins.isFunction extra then extra pkgs else extra); }
      );
    overrideEnv = patch: build (spec // (if builtins.isFunction patch then patch spec else patch));
  };

  mkDotnetSdk = pkgs: pkgs.local.dotnet-sdk;
  packagePriority = pkg: pkg.meta.priority or lib.meta.defaultPriority;

  selectPython =
    requires: interpreters:
    let
      inherit (inputs.pyproject-nix.lib.pep440) comparators parseVersion parseVersionConds;
      conditions = parseVersionConds requires;
      matches =
        python:
        lib.all ({ op, version }: comparators.${op} (parseVersion python.version) version) conditions;
    in
    lib.findFirst matches (throw "No configured Python satisfies requires-python = ${requires}")
      interpreters;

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
      uv ? null,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin;
      # Keep wheel build flags and *-config programs off the host's compiler search paths.
      build = lib.optionalAttrs (uv ? nativeLibs) (mkNativePrefix pkgs uv.nativeLibs);
      prefix = build.prefix or nativePrefix;
      native = prefix != null || uv ? compiler || uv ? sdk || uv ? deploymentTarget || variables != { };
      variables = lib.mapAttrs (_: expandNativeStr prefix) (uv.variables or { });
      cc = uv.compiler or pkgs.stdenv.cc;
      sdk = uv.sdk or null;
      deploymentTarget = uv.deploymentTarget or null;
      # A source-built wheel can retain store paths from its compiler and native libraries.
      abi = builtins.substring 0 24 (
        builtins.hashString "sha256" (
          builtins.toJSON {
            inherit sdk deploymentTarget variables;
            nativePrefix = prefix;
            compiler = toString cc;
            pythons = map toString ([ primary ] ++ secondary);
          }
        )
      );
      loader = if isDarwin then "DYLD_FALLBACK_LIBRARY_PATH" else "LD_LIBRARY_PATH";
      loaderArgs = [
        "--prefix"
        loader
        ":"
        "${prefix}/lib"
      ]
      ++ lib.optionals isDarwin [
        "--suffix"
        loader
        ":"
        "/usr/local/lib:/lib:/usr/lib"
      ];
      wrapPy =
        py:
        if !native then
          py
        else
          (py.buildEnv.override {
            makeWrapperArgs = lib.optionals (prefix != null) (map lib.escapeShellArg loaderArgs);
          }).overrideAttrs
            (old: lib.optionalAttrs (uv != null) { name = "${old.name}-${abi}"; });
      interpreter = wrapPy primary;
      versionedOnly =
        py:
        let
          name = "bin/python${py.pythonVersion}";
        in
        pkgs.linkFarm "python-${py.pythonVersion}-versioned" [
          {
            inherit name;
            path = "${wrapPy py}/${name}";
          }
        ];
      uvPackage = if native then nativeUv else uv.package;
      nativeUv = pkgs.symlinkJoin {
        name = "uv-native-${abi}";
        paths = [ uv.package ];
        nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
        postBuild =
          let
            buildVariables =
              (build.variables or { })
              // variables
              // {
                CC = lib.getExe' cc "${cc.targetPrefix}cc";
                CXX = lib.getExe' cc "${cc.targetPrefix}c++";
              }
              // lib.optionalAttrs (sdk != null) { SDKROOT = sdk; }
              // lib.optionalAttrs (deploymentTarget != null) { MACOSX_DEPLOYMENT_TARGET = deploymentTarget; };
            args = lib.escapeShellArgs (
              lib.optionals (build ? configTools) [
                "--prefix"
                "PATH"
                ":"
                "${build.configTools}/bin"
              ]
              ++ lib.concatLists (
                lib.mapAttrsToList (name: value: [
                  "--set"
                  name
                  value
                ]) buildVariables
              )
            );
          in
          lib.concatMapStringsSep "\n" (exe: ''wrapProgram "$out/bin/${exe}" ${args}'') [
            "uv"
            "uvx"
          ];
      };
      inherit (inputs.pyproject-nix.lib.pep508) evalMarkers mkEnviron parseMarkers;
      target = mkEnviron primary;
      sync =
        uv != null
        && (
          !(uv ? environments) || lib.any (marker: evalMarkers target (parseMarkers marker)) uv.environments
        );
      project = uv.project or ".";
      venv = ".venv";
      environment = "${rootMarker}/${lib.optionalString (project != ".") "${project}/"}${venv}";
    in
    {
      packages = [
        interpreter
      ]
      ++ map versionedOnly secondary
      ++ lib.optional (uv != null) (lib.hiPrio uvPackage);
      variables = {
        UV_PYTHON_PREFERENCE = "only-system";
        UV_PYTHON_DOWNLOADS = "never";
        UV_PYTHON = null;
      }
      // lib.optionalAttrs (uv ? cacheDir) { UV_CACHE_DIR = "${uv.cacheDir}/${abi}"; }
      // lib.optionalAttrs sync { VIRTUAL_ENV.ifDir = environment; }
      // lib.optionalAttrs (sync && project != ".") { UV_PROJECT = "${rootMarker}/${project}"; };
      path = lib.optional sync "${environment}/bin";
      setup = lib.optional sync {
        name = uv.step or "uv";
        dir = project;
        # Root the executable uv kept, even when two store outputs share the same hard link.
        run = ''
          UV_PROJECT_ENVIRONMENT=${venv} ${lib.getExe' uvPackage "uv"} sync --project . --locked --no-active --all-packages --python ${lib.getExe' interpreter "python${primary.pythonVersion}"}
          nix build --out-link ${venv}/.nix ${venv}/bin/python
        '';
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
      host = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs.buildPackages;
      specs = if builtins.isAttrs spec && spec ? default then spec else { default = spec; };
      toml = (pkgs.formats.toml { }).generate;
      rows = lib.mapAttrs (
        _: input:
        let
          selection =
            if lib.isPath input then
              let
                contents = builtins.readFile input;
                legacy = builtins.match "([^\r\n]+)\r?\n?" contents;
              in
              if legacy == null then (fromTOML contents).toolchain else { channel = lib.head legacy; }
            else
              input;
          inherit (selection) channel;
          name = if lib.hasSuffix "-${host}" channel then channel else "${channel}-${host}";
          manifest = rustBin._internal.selectManifest { inherit channel; };
          # rustup adds the target standard libraries. Dylint loads one host compiler.
          foreign = lib.remove host (selection.targets or [ ]);
          selected = (mkRustToolchain pkgs selection).overrideAttrs (old: {
            paths = lib.subtractLists (map (
              target: toString (dist._components.${target}.rustc-dev or "")
            ) foreign) old.paths;
          });
          matchesTarget =
            target: target == "*" || target == host || lib.elem target (selection.targets or [ ]);
          packages = lib.mapAttrs (
            _: pkg: pkg // { target = lib.mapAttrs (_: target: target // { available = true; }) pkg.target; }
          ) manifest.pkg;
          components = lib.concatLists (
            lib.mapAttrsToList (
              pkg: entry:
              map (target: { inherit pkg target; }) (lib.filter matchesTarget (lib.attrNames entry.target))
            ) (removeAttrs packages [ "rust" ])
          );
          dist = rustBin._internal.toolchainFromManifest manifest;
          installed = lib.filter (
            component:
            let
              target = if component.target == "*" then host else component.target;
            in
            lib.elem "${dist._components.${target}.${component.pkg}}" selected.paths
          ) components;
          description = toml "multirust-channel-manifest.toml" {
            manifest-version = "2";
            inherit (manifest) date renames profiles;
            pkg = packages // {
              rust = packages.rust // {
                target = packages.rust.target // {
                  ${host} = packages.rust.target.${host} // {
                    extensions = lib.subtractLists packages.rust.target.${host}.components components;
                  };
                };
              };
            };
          };
          state = toml "multirust-config.toml" {
            config_version = "1";
            components = installed;
          };
          # rustup reads the same immutable distribution and selected components Nix installs.
          toolchain = pkgs.symlinkJoin {
            name = "rustup-${name}";
            paths = [ selected ];
            postBuild = ''
              ln -s ${description} "$out/lib/rustlib/multirust-channel-manifest.toml"
              ln -s ${state} "$out/lib/rustlib/multirust-config.toml"
            '';
          };
        in
        {
          inherit name toolchain;
          has = pkg: lib.any (component: component.pkg == pkg) installed;
        }
      ) specs;
      rustupHome = pkgs.linkFarm "rustup-home" (
        [
          {
            name = "settings.toml";
            path = toml "settings.toml" {
              version = "12";
              default_toolchain = rows.default.name;
              auto_self_update = "disable";
            };
          }
        ]
        ++ lib.mapAttrsToList (_: row: {
          name = "toolchains/${row.name}";
          path = row.toolchain;
        }) rows
      );
    in
    {
      packages = [
        pkgs.rustup
        (lib.lowPrio rows.default.toolchain)
      ];
      variables = {
        RUSTUP_HOME = "${rustupHome}";
        RUSTUP_AUTO_INSTALL = "0";
        RUST_SRC_PATH =
          if rows.default.has "rust-src" then
            "${rows.default.toolchain}/lib/rustlib/src/rust/library"
          else
            null;
      }
      // lib.concatMapAttrs (
        alias: row:
        let
          upper = lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] alias);
        in
        {
          "RUSTC_${upper}" = "${row.toolchain}/bin/rustc";
        }
        // lib.optionalAttrs (row.has "clippy-preview") {
          "CLIPPY_DRIVER_${upper}" = "${row.toolchain}/bin/clippy-driver";
        }
      ) (removeAttrs rows [ "default" ]);
      toolchains = lib.mapAttrs (_: row: row.toolchain) rows;
    };

  fetchRustcSource =
    pkgs:
    { date, hash }:
    let
      src = pkgs.fetchurl {
        url = "https://static.rust-lang.org/dist/${date}/rustc-nightly-src.tar.xz";
        inherit hash;
      };
    in
    pkgs.runCommand "rustc-nightly-${date}-src" { nativeBuildInputs = [ pkgs.xz ]; } ''
      mkdir -p "$out"
      tar -xf ${src} -C "$out" --strip-components=1 --exclude='*/src/llvm-project'
    '';

  mkTreeSitterGrammars =
    pkgs:
    {
      name ? "ast-grep-grammars",
      prebuilt ? { },
      custom ? { },
      nodejs ? pkgs.nodejs_27,
    }:
    let
      compile =
        language: spec:
        let
          upstream = pkgs.tree-sitter.grammars."tree-sitter-${language}";
        in
        (pkgs.tree-sitter.buildGrammar {
          inherit language;
          version = spec.version or upstream.version;
          src = spec.src or upstream.src;
        }).overrideAttrs
          (
            old:
            lib.optionalAttrs (spec ? grammarJs) {
              nativeBuildInputs = old.nativeBuildInputs ++ [
                pkgs.tree-sitter
                nodejs
              ];
              preBuild = "tree-sitter generate -o src ${lib.escapeShellArg spec.grammarJs}";
            }
          );
    in
    pkgs.linkFarm name (
      lib.mapAttrsToList (language: grammar: {
        name = "share/ast-grep/${language}.so";
        path = "${grammar}/parser";
      }) (prebuilt // lib.mapAttrs compile custom)
    );

  mkNakedShell =
    pkgs:
    {
      name,
      packages ? [ ],
      shellHook ? "",
      meta ? { },
      passthru ? { },
      activation ? null,
    }:
    let
      spec = {
        inherit
          name
          packages
          activation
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
        # Prefer the first declared provider among packages with the same priority.
        paths = lib.imap0 (
          index: package: lib.setPrio (packagePriority package * (lib.length packages + 1) + index) package
        ) (lib.unique packages);
        pathsToLink = [
          "/bin"
          "/share"
        ];
        derivationArgs.allowSubstitutes = true;
        # Keep the store paths in variable and hook values reachable from the profile's GC root.
        postBuild = lib.optionalString (activation != null) ''
          printf '%s\n' ${lib.escapeShellArg (builtins.toJSON activation)} > "$out/.flakenv-activation.json"
        '';
      };
      nakedStdenv = pkgs.writeTextFile {
        name = "naked-stdenv";
        destination = "/setup";
        text = ''
          : ''${outputs:=out}
          runHook() { unset -f runHook; eval "$shellHook"; }
        '';
      };
      fullPassthru =
        envOverrides pkgs (mkNakedShell pkgs) spec
        // passthru
        // lib.optionalAttrs (activation != null) {
          flakenvActivation = activation // {
            version = 1;
            profile = "${profile}";
            derivation = profile.drvPath;
          };
        }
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
          if [[ -n ''${NIX_BUILD_TOP-} && ''${NIX_BUILD_TOP} == */nix-shell.* ]]; then
            _dev_tmp=''${NIX_BUILD_TOP%/*}
            _dev_tmp=''${_dev_tmp%/}
            [[ ! -d ''${NIX_BUILD_TOP} ]] || ${rm} -rf "''${NIX_BUILD_TOP}"
            unset NIX_BUILD_TOP TEMP TEMPDIR TMP
            if [[ -n ''${_dev_tmp} && -d ''${_dev_tmp} ]]; then export TMPDIR="''${_dev_tmp}"; else unset TMPDIR; fi
            unset _dev_tmp
          else
            unset NIX_BUILD_TOP TEMP TEMPDIR TMP
          fi
          [[ ''${SHELL-} != /noshell && ''${SHELL-} != /sbin/nologin ]] || export SHELL=${lib.escapeShellArg bash}
        fi
        unset NIX_BUILD_CORES NIX_STORE builder name out shellHook stdenv system dontAddDisableDepTrack outputs
        PATH="''${PATH:+:''${PATH}:}"
        PATH=''${PATH//:\/path-not-set:/:}
        PATH=''${PATH#:}
        PATH=''${PATH%:}
        export PATH="${profile}/bin''${PATH:+:''${PATH}}"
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
      emptyResult = {
        packages = [ ];
        variables = { };
      };
      pythonResult =
        if python == null then
          emptyResult
        else
          mkPythonPair pkgs (
            python
            // {
              nativePrefix = python.nativePrefix or nativePrefix;
            }
          );
      rustResult = if rust == null then emptyResult else mkRustToolchains pkgs rust;
      allPackages = lib.unique (
        lib.remove (python.uv.package or null) packages
        ++ (native.packages or [ ])
        ++ pythonResult.packages
        ++ rustResult.packages
      );
      mergedVars =
        (native.variables or { })
        // pythonResult.variables
        // rustResult.variables
        // (lib.mapAttrs (_: expandNativeVal nativePrefix) variables);
      expandedPath = map (expandNativeVal nativePrefix) ((pythonResult.path or [ ]) ++ path);
      varScript = lib.concatLines (lib.mapAttrsToList renderVar mergedVars);
      steps = setup ++ (pythonResult.setup or [ ]);
      stepNames = lib.unique (map (step: step.name) steps);
      stepsByName = lib.mapAttrs (
        _:
        lib.foldl' (
          prev: next:
          if prev ? steps && next ? steps then next // { steps = prev.steps ++ next.steps; } else next
        ) { }
      ) (lib.groupBy (step: step.name) steps);
      leaves = lib.filter (name: stepsByName.${name} ? run) stepNames;
      expandStep =
        ancestors: step:
        let
          row = stepsByName.${step} or (throw "${name}: unknown setup step ${step}");
        in
        if lib.elem step ancestors then
          throw "${name}: cyclic setup: ${lib.concatStringsSep " -> " (ancestors ++ [ step ])}"
        else if row ? steps then
          lib.concatMap (expandStep (ancestors ++ [ step ])) row.steps
        else
          [ step ];
      envInitScript = ''
        ${lib.optionalString (expandedPath != [ ]) ''
          __dev_path=""
          ${lib.concatMapStringsSep "\n" (
            entry:
            (
              if builtins.isString entry then
                ''__dev_entry="${escapeDoubleQuoted entry}"''
              else
                runAtRoot "__dev_entry" entry.command
            )
            + ''

              [[ -z "$__dev_entry" ]] || __dev_path+="''${__dev_path:+:}$__dev_entry"
            ''
          ) expandedPath}
          [[ -z ''${__dev_path} ]] || export PATH="''${__dev_path}''${PATH:+:''${PATH}}"
          unset __dev_path __dev_entry
        ''}
        ${pinHostPath}
        ${varScript}
      '';
      nativeKeys = lib.remove "PATH" (lib.attrNames mergedVars);
      captureVars = lib.concatMapStringsSep " " (key: ''"''${${key}+x}" "''${${key}-}"'') nativeKeys;
      nativeBefore = ''
        if [[ -n ''${NIX_GCROOT-} ]]; then
          __dev_before=(x "''${nix_saved_PATH-}" ${captureVars})
        fi
      '';
      nativeAfter = ''
        if [[ -n ''${NIX_GCROOT-} ]]; then
          _FLAKENV_NATIVE_ROOT=$__dev_root
          _FLAKENV_NATIVE_STATE=$(${lib.getExe pkgs.jq} -cn \
            --argjson keys ${lib.escapeShellArg (builtins.toJSON ([ "PATH" ] ++ nativeKeys))} --args '
            def value($i): if .[$i] == "x" then .[$i + 1] else null end;
            $ARGS.positional as $values | ($keys | length * 2) as $offset
            | $keys | to_entries | map(
                .key as $i | {
                  key: .value,
                  value: ($values | {before: value(2 * $i), after: value($offset + 2 * $i)})
                })
            | from_entries
          ' -- "''${__dev_before[@]}" "''${PATH+x}" "''${PATH-}" ${captureVars}) || exit "$?"
          export _FLAKENV_NATIVE_ROOT _FLAKENV_NATIVE_STATE
          unset __dev_before
        fi
      '';
      setupApp =
        if stepNames == [ ] then
          null
        else
          pkgs.writeShellApplication {
            name = "dev-setup";
            runtimeInputs = lib.sortOn packagePriority allPackages;
            text = ''
              shopt -s array_expand_once
              declare -A _setup_done=()
              _setup_plan=()
              if (( $# == 0 )); then
                set -- ${lib.escapeShellArgs leaves}
              fi
              for _step in "$@"; do
                case $_step in
                  ${lib.concatMapStringsSep "\n" (step: ''
                    ${lib.escapeShellArg step}) _setup_plan+=(${lib.escapeShellArgs (expandStep [ ] step)}) ;;
                  '') stepNames}
                  *) printf 'setup: unknown step %s\n' "$_step" >&2; exit 2 ;;
                esac
              done
              ${locateRoot}
              case ''${_FLAKENV_NATIVE_ROOT:-''${_FLAKENV_ACTIVE_DIR-}} in
                ""|"$__dev_root"|"$__dev_root#"*) ;;
                *) printf 'setup: enter the development shell for %s first\n' "$__dev_root" >&2; exit 1 ;;
              esac
              ${envInitScript}
              for _step in "''${_setup_plan[@]}"; do
                [[ ! -v '_setup_done[$_step]' ]] || continue
                _setup_done[$_step]=1
                case $_step in
                  ${lib.concatMapStrings (
                    step:
                    let
                      row = stepsByName.${step};
                    in
                    ''
                      ${lib.escapeShellArg step})
                        (
                          cd -- "${escapeDoubleQuoted "${rootMarker}/${row.dir or "."}"}" || exit "$?"
                          ${atRoot (expandNativeStr nativePrefix row.run)}
                        )
                        ;;
                    ''
                  ) leaves}
                esac
              done
            '';
          };
      shellHook = ''
        ${locateRoot}
        ${nativeBefore}
        ${envInitScript}
        ${extraShellHook}
        ${lib.optionalString (mergedVars ? PATH || extraShellHook != "") pinHostPath}
        ${nativeAfter}
        unset __dev_root
      '';
    in
    mkNakedShell pkgs {
      inherit name shellHook meta;
      activation = {
        path = expandedPath;
        variables = mergedVars;
        hook = extraShellHook;
        watches = lib.unique watchFiles;
      };
      packages = allPackages ++ lib.optional (setupApp != null) setupApp;
      passthru =
        passthru
        // envOverrides pkgs (mkDevEnv pkgs) spec
        // {
          inherit nativePrefix;
          setup = setupApp;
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
      values = key: lib.concatMap (slice: lib.optional (slice ? ${key}) slice.${key}) slices;
    in
    mkDevEnv pkgs (
      lib.genAttrs [ "packages" "nativeLibs" "watchFiles" "setup" ] (key: lib.concatLists (values key))
      // {
        inherit name;
        python = lib.foldl' mergePython null (values "python");
        rust = lib.foldl' mergeRust null (values "rust");
        variables = lib.mergeAttrsList (values "variables");
        path = lib.concatLists (lib.reverseList (values "path"));
        extraShellHook = lib.concatLines (lib.filter (hook: hook != "") (values "extraShellHook"));
      }
    );

  mkCiReproApp =
    pkgs:
    pkgs.writeShellApplication {
      name = "ci-repro";
      text = ''
        slice=''${1:?usage: ci-repro <devShell-attr> [--] <command...>}
        shift
        [[ ''${1-} != -- ]] || shift
        exec nix develop --no-update-lock-file --ignore-env \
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

  option = type: default: mkOption { inherit type default; };
  relativePath = types.addCheck types.str (
    path: path != "" && !lib.hasPrefix "/" path && !(lib.elem ".." (lib.splitString "/" path))
  );
  operation =
    keys:
    types.addCheck (types.attrsOf types.str) (
      value: lib.elem (builtins.attrNames value) (map lib.singleton keys)
    );
  setupStep = types.addCheck (types.attrsOf (types.either types.str (types.listOf types.str))) (
    step:
    lib.elem (builtins.attrNames step) [
      [
        "name"
        "run"
      ]
      [
        "dir"
        "name"
        "run"
      ]
      [
        "name"
        "steps"
      ]
    ]
    && builtins.isString step.name
    && step.name != ""
    && (if step ? run then builtins.isString step.run else builtins.isList step.steps)
    && (!(step ? dir) || relativePath.check step.dir)
  );
  namedSetup = types.attrsOf (
    types.either types.str (types.either (types.listOf types.str) (types.attrsOf types.str))
  );
  namedSteps = lib.mapAttrsToList (
    name: value:
    {
      inherit name;
    }
    // {
      string.run = value;
      list.steps = value;
      set = value;
    }
    .${builtins.typeOf value}
  );
  slice = types.submodule {
    options = {
      packages = option (types.listOf types.package) [ ];
      nativeLibs = option (types.listOf types.package) [ ];
      python = option (types.nullOr (types.attrsOf types.raw)) null;
      rust = option (types.nullOr (types.either types.path (types.attrsOf types.raw))) null;
      path = option (types.listOf (types.either types.str (operation [ "command" ]))) [ ];
      variables = mkOption {
        type = types.attrsOf (
          types.nullOr (
            types.either types.str (operation [
              "default"
              "command"
              "ifDir"
            ])
          )
        );
        default = { };
        apply = lib.mapAttrs (
          name: value:
          if builtins.match "[A-Za-z_][A-Za-z0-9_]*" name != null then
            value
          else
            throw "devEnvs: invalid variable name ${name}"
        );
      };
      watchFiles = option (types.listOf relativePath) [ ];
      setup = option (types.coercedTo namedSetup namedSteps (types.listOf setupStep)) [ ];
      extraShellHook = option types.lines "";
    };
  };

  envsFlakeModule =
    {
      config,
      flake-parts-lib,
      self,
      ...
    }:
    let
      topConfig = config;
    in
    {
      key = "platform:flakeModules.envs";
      imports = [
        {
          key = "platform:options.flake.lib";
          options.flake.lib = option (types.lazyAttrsOf types.raw) { };
        }
      ];
      options.devEnvs = {
        routes = option (types.attrsOf (types.listOf relativePath)) { };
        routeWatches = option (types.listOf relativePath) [ ];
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
          shellSpecType = types.coercedTo (types.listOf sliceNameType) (slices: { inherit slices; }) (
            types.submodule {
              options = {
                slices = mkOption { type = types.listOf sliceNameType; };
                systems = option (types.nullOr (types.listOf types.str)) null;
              };
            }
          );
        in
        {
          options.devEnvs = {
            slices = option (types.lazyAttrsOf slice) { };
            shells = option (types.lazyAttrsOf shellSpecType) { };
            enableCiRepro = option types.bool true;
            enableCheck = option types.bool true;
          };
          config =
            let
              activeSpecs = lib.filterAttrs (
                _: spec: spec.systems == null || lib.elem system spec.systems
              ) config.devEnvs.shells;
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
        source = self.outPath;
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
    default = lib.genAttrs config.systems (_: lib.attrNames declaredShells);
  };

  # --- [MODULE_ARGUMENTS] ---------------------------------------------------------------

  config._module.args = { inherit mkRustToolchain; };

  # --- [DEFINITIONS] --------------------------------------------------------------------

  config.devEnvs.routeWatches = [ "modules/packages/pins.json" ];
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
      mkCiReproApp
      mkDevEnv
      mkDotnetSdk
      mkNakedShell
      mkNativePrefix
      mkPythonPair
      mkRustToolchain
      mkRustToolchains
      mkTreeSitterGrammars
      selectPython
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
            pkgs.local.ty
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
