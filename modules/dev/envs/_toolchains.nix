# Language rows: `resolve` completes a slice spec from project manifests, `render` turns a shell's merged spec into fragments
# Variables are strings or `{ command }`, whose output in the checkout root sets them and whose empty output leaves them unset
{
  checkoutCache,
  inputs,
  lib,
}:
let
  root = "@root@";
  cacheRoot = "${root}/${checkoutCache}";
  at = dir: name: lib.removePrefix "./" "${dir}/${name}";
  when = condition: value: if condition then value else null;

  # Major a manifest range names, as nixpkgs carries one release per major
  major = range: lib.mapNullable lib.head (builtins.match "[^0-9]*([0-9]+).*" range);

  # --- [RUST] ---------------------------------------------------------------------------

  # Read-only rustup home of every selected toolchain, queried by rustup-driven tools such as Dylint
  mkRustToolchains =
    pkgs: rows:
    let
      host = pkgs.stdenv.hostPlatform.rust.rustcTarget;
      rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs.buildPackages;
      toml = (pkgs.formats.toml { }).generate;
      resolved = lib.mapAttrs (
        _: selection:
        let
          inherit (selection) channel;
          name = "${lib.removeSuffix "-${host}" channel}-${host}";
          manifest = rustBin._internal.selectManifest { inherit channel; };
          dist = rustBin._internal.toolchainFromManifest manifest;
          # rustup adds target standard libraries; Dylint loads one host compiler
          selected =
            ((rustBin.fromRustupToolchain selection).override { enableLibsecret = false; }).overrideAttrs
              (old: {
                paths = lib.subtractLists (map (target: toString (dist._components.${target}.rustc-dev or "")) (
                  lib.remove host selection.targets
                )) old.paths;
              });
          packages = lib.mapAttrs (
            _: pkg: pkg // { target = lib.mapAttrs (_: target: target // { available = true; }) pkg.target; }
          ) manifest.pkg;
          installed =
            removeAttrs packages [ "rust" ]
            |> lib.mapAttrsToList (
              pkg: entry:
              lib.attrNames entry.target
              |> lib.filter (target: target == "*" || target == host || lib.elem target selection.targets)
              |> map (target: {
                inherit pkg target;
              })
            )
            |> lib.concatLists
            |> lib.filter (
              { pkg, target }:
              lib.elem "${dist._components.${{ "*" = host; }.${target} or target}.${pkg}}" selected.paths
            );
          description = toml "multirust-channel-manifest.toml" {
            manifest-version = "2";
            inherit (manifest) date renames profiles;
            pkg = lib.recursiveUpdate packages {
              rust.target.${host}.extensions =
                lib.subtractLists packages.rust.target.${host}.components
                  installed;
            };
          };
          state = toml "multirust-config.toml" {
            config_version = "1";
            components = installed;
          };
        in
        {
          inherit name;
          has = pkg: lib.any (component: component.pkg == pkg) installed;
          toolchain = pkgs.symlinkJoin {
            name = "rustup-${name}";
            paths = [ selected ];
            postBuild = ''
              ln -s ${description} "$out/lib/rustlib/multirust-channel-manifest.toml"
              ln -s ${state} "$out/lib/rustlib/multirust-config.toml"
            '';
          };
        }
      ) rows;
      inherit (resolved) default;
      rustupHome = pkgs.linkFarm "rustup-home" (
        {
          "settings.toml" = toml "settings.toml" {
            version = "12";
            default_toolchain = default.name;
            auto_self_update = "disable";
          };
        }
        // lib.mapAttrs' (_: row: lib.nameValuePair "toolchains/${row.name}" row.toolchain) resolved
      );
    in
    {
      # rustc links through `cc`, which Linux hosts take from the Nix compiler wrapper and macOS from Xcode
      packages = [
        pkgs.rustup
        (lib.lowPrio default.toolchain)
      ]
      ++ lib.optional pkgs.stdenv.hostPlatform.isLinux (lib.lowPrio pkgs.stdenv.cc);
      variables = {
        RUSTUP_HOME = "${rustupHome}";
        RUSTUP_AUTO_INSTALL = "0";
        RUSTUP_TOOLCHAIN = default.name;
        RUST_SRC_PATH = when (default.has "rust-src") "${default.toolchain}/lib/rustlib/src/rust/library";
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
      ) (removeAttrs resolved [ "default" ]);
    };

  # --- [PYTHON] -------------------------------------------------------------------------

  # Build ABI a uv cache serves: the interpreter release and wheel build variables a shell holds, empty where it holds neither
  abiOf = attrs: builtins.substring 0 24 (builtins.hashString "sha256" (builtins.toJSON attrs));

  # A slice's UV_CACHE_DIR names the folder holding one uv cache per ABI; uv's clean of a retired ABI waits until no uv
  # process reads it, then the folder its lock file leaves goes
  uvCache =
    uv: variables: key:
    lib.optionalAttrs (builtins.isString (variables.UV_CACHE_DIR or null)) {
      uv-cache = {
        variable = "UV_CACHE_DIR";
        dir = variables.UV_CACHE_DIR;
        inherit key;
        remove = ''${lib.getExe' uv "uv"} cache clean --quiet --cache-dir "$1" && rm -f -- "$1/.lock" && rmdir -- "$1"'';
      };
    };

  # Source-built wheels retain compiler and native library store paths, so each build ABI owns its interpreter, uv cache and uv
  mkPython =
    pkgs:
    {
      spec,
      interpreter,
      interpreters,
      environments,
      variables,
      deploymentTarget,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      native = spec.nativeLibs != [ ];
      prefix = pkgs.symlinkJoin {
        name = "native-prefix";
        paths = lib.unique (
          lib.concatMap (p: [
            (lib.getLib p)
            (lib.getDev p)
          ]) spec.nativeLibs
          ++ map lib.getLib (
            lib.optionals isLinux [
              pkgs.stdenv.cc.cc
              pkgs.zlib
            ]
          )
        );
      };
      configTools = pkgs.runCommandLocal "native-config-tools" { } ''
        mkdir -p "$out/bin"
        for f in ${prefix}/bin/*-config; do
          [[ ! -x $f ]] || ln -s "$f" "$out/bin/"
        done
      '';
      cc = lib.defaultTo pkgs.stdenv.cc spec.compiler;
      buildVariables =
        lib.optionalAttrs native {
          CMAKE_PREFIX_PATH = "${prefix}";
          CPATH = "${prefix}/include";
          LDFLAGS = "-L${prefix}/lib -Wl,-rpath,${prefix}/lib";
          PKG_CONFIG_PATH = "${prefix}/lib/pkgconfig:${prefix}/share/pkgconfig";
        }
        // lib.mapAttrs (_: lib.replaceStrings [ "@native@" ] [ "${prefix}" ]) spec.variables
        // {
          CC = lib.getExe' cc "${cc.targetPrefix}cc";
          CXX = lib.getExe' cc "${cc.targetPrefix}c++";
        }
        // lib.optionalAttrs (spec.sdk != null) { SDKROOT = "${spec.sdk}"; }
        // lib.optionalAttrs (isDarwin && deploymentTarget != null) {
          MACOSX_DEPLOYMENT_TARGET = deploymentTarget;
        };
      build = native || spec.compiler != null || spec.sdk != null || spec.variables != { };
      # Shells building no wheels key their ABI by interpreter release alone
      abi = abiOf (
        { python = interpreter.pythonVersion; } // lib.optionalAttrs build { inherit buildVariables; }
      );
      loader = if isDarwin then "DYLD_FALLBACK_LIBRARY_PATH" else "LD_LIBRARY_PATH";
      wrap =
        py:
        if build then
          (py.buildEnv.override {
            makeWrapperArgs = lib.optionals native (
              [ "--prefix ${loader} : ${prefix}/lib" ]
              ++ lib.optional isDarwin "--suffix ${loader} : /usr/local/lib:/lib:/usr/lib"
            );
          }).overrideAttrs
            (old: {
              name = "${old.name}-${abi}";
            })
        else
          py;
      python = wrap interpreter;
      uv =
        if build then
          pkgs.symlinkJoin {
            name = "uv-native-${abi}";
            paths = [ pkgs.local.uv ];
            nativeBuildInputs = [ pkgs.makeBinaryWrapper ];
            postBuild = ''
              for exe in uv uvx; do
                wrapProgram "$out/bin/$exe" ${
                  toString (
                    lib.optional native "--prefix PATH : ${configTools}/bin"
                    ++ lib.mapAttrsToList (name: value: "--set ${name} ${lib.escapeShellArg value}") buildVariables
                  )
                }
              done
            '';
          }
        else
          pkgs.local.uv;
      inherit (inputs.pyproject-nix.lib.pep508) evalMarkers mkEnviron parseMarkers;
      sync =
        spec.sync
        && (
          environments == null
          || lib.any (marker: evalMarkers (mkEnviron interpreter) (parseMarkers marker)) environments
        );
      venv = "${root}/${at spec.project ".venv"}";
    in
    {
      # Every uv root of the checkout finds its interpreter in this shell, others under their versioned names alone
      packages = [
        python
        (lib.hiPrio uv)
      ]
      ++ map (
        other:
        pkgs.linkFarm "python${other.pythonVersion}" {
          "bin/python${other.pythonVersion}" = lib.getExe' (wrap other) "python${other.pythonVersion}";
        }
      ) (lib.filter (other: other.pythonVersion != interpreter.pythonVersion) interpreters);
      variables = {
        UV_PYTHON_PREFERENCE = "only-system";
        UV_PYTHON_DOWNLOADS = "never";
      }
      // lib.optionalAttrs sync {
        VIRTUAL_ENV.command = "[[ ! -d ${venv} ]] || printf %s ${venv}";
      }
      // lib.optionalAttrs (sync && spec.project != ".") { UV_PROJECT = "${root}/${spec.project}"; };
      path = lib.optional sync "${venv}/bin";
      caches = uvCache uv variables abi;
      roots = lib.optionalAttrs sync {
        ${
          "python-"
          + ({ "." = "root"; }.${spec.project} or (lib.replaceStrings [ "/" "." ] [ "-" "-" ] spec.project))
        } =
          python;
      };
      # GC root for the linked interpreter lives in the coalesced `.cache/dev-roots`
      setup = lib.optionalAttrs sync {
        ${{ "." = "uv"; }.${spec.project} or (baseNameOf spec.project)} = {
          dir = spec.project;
          run = ''
            UV_PROJECT_ENVIRONMENT=.venv ${lib.getExe' uv "uv"} sync --project . --locked --no-active --all-packages --python ${lib.getExe' python "python${interpreter.pythonVersion}"}
            ln -sfn ${python} .venv/.nix
          '';
        };
      };
    };
in
{
  inherit
    abiOf
    cacheRoot
    root
    uvCache
    when
    ;

  fetchRustcSource =
    pkgs:
    { toolchain, hash }:
    let
      date = lib.removePrefix "nightly-" (lib.importTOML toolchain).toolchain.channel;
    in
    pkgs.runCommand "rustc-nightly-${date}-src"
      {
        src = pkgs.fetchurl {
          url = "https://static.rust-lang.org/dist/${date}/rustc-nightly-src.tar.xz";
          inherit hash;
        };
      }
      ''
        mkdir -p "$out"
        tar -xf "$src" -C "$out" --strip-components=1 --exclude='*/src/llvm-project'
      '';

  # --- [ROWS] ---------------------------------------------------------------------------

  # `exists rel` tests and `file rel` locates a project file, and `uvRoots` names the routed folders holding a uv lock
  rows =
    {
      pkgs,
      exists,
      file,
      uvRoots,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      json = rel: lib.optionalAttrs (exists rel) (lib.importJSON (file rel));
      toml = rel: lib.optionalAttrs (exists rel) (lib.importTOML (file rel));
      text = rel: lib.optionalString (exists rel) (builtins.readFile (file rel));
      # Packages of the numbered family `prefix<N>`, newest first, probed by name
      family =
        set: prefix:
        lib.concatMap (n: lib.optional (set ? "${prefix}${toString n}") set."${prefix}${toString n}") (
          lib.reverseList (lib.range 1 99)
        );
      pythons = family pkgs "python3";
      packageJson = json "package.json";
      # package.json `devEngines` rows hold one object or a list of alternatives
      devEngine =
        field: name:
        (lib.findFirst (row: row.name or null == name) { } (
          lib.toList (packageJson.devEngines.${field} or [ ])
        )).version or null;
      pnpmLock = exists "pnpm-lock.yaml";
      pnpmRange = lib.findFirst (range: range != null) (when pnpmLock "") [
        (lib.mapNullable lib.head (builtins.match "pnpm@(.+)" (packageJson.packageManager or "")))
        (devEngine "packageManager" "pnpm")
        (packageJson.engines.pnpm or null)
      ];
      # Strip line comments and block-comment lines so commented `.macOS(...)` entries never mis-match
      packageSwiftCode =
        lib.splitString "\n" (text "Package.swift")
        |> map (line: builtins.head (lib.splitString "//" line))
        |> lib.filter (
          line:
          let
            trimmed = lib.trim line;
          in
          !(lib.hasPrefix "/*" trimmed || lib.hasPrefix "*" trimmed)
        )
        |> lib.concatStringsSep "\n";
      # SwiftPM platforms entry `.macOS(.v27)` or `.macOS("27.1")` states the macOS deployment target
      deploymentTarget = lib.mapNullable (
        m:
        lib.versions.pad 2 (
          lib.replaceStrings [ "_" ] [ "." ] (lib.findFirst (v: v != null) "" (lib.tail m))
        )
      ) (builtins.match ".*\\.macOS\\((\\.v([0-9_]+)|\"([0-9.]+)\")\\).*" packageSwiftCode);
      interpreterFor =
        project:
        let
          inherit (inputs.pyproject-nix.lib.pep440) comparators parseVersion parseVersionConds;
          pin = lib.optional (exists (at project ".python-version")) (
            lib.head (lib.splitString "\n" (lib.trim (text (at project ".python-version"))))
          );
          requires = (toml (at project "pyproject.toml")).project.requires-python or null;
          constraints = lib.optionals (requires != null) (parseVersionConds requires);
          candidates = lib.filter (
            python:
            lib.all (version: lib.hasPrefix "${version}." "${python.version}.") pin
            && lib.all ({ op, version }: comparators.${op} (parseVersion python.version) version) constraints
          ) pythons;
          explicit = pin != [ ] || lib.any (spec: spec.version.pre != null) constraints;
        in
        lib.findFirst (python: explicit || (parseVersion python.version).pre == null) (lib.head (
          candidates ++ [ (throw "devEnvs: no Python satisfies ${project}") ]
        )) candidates;
    in
    {
      rust = {
        resolve =
          spec:
          let
            project = spec.project or ".";
            base = {
              profile = "minimal";
              components = [ ];
              targets = [ ];
            };
          in
          base
          // (toml (at project "rust-toolchain.toml")).toolchain or {
            channel = "stable";
          }
          // spec
          // {
            inherit project;
            aliases = lib.mapAttrs (_: alias: base // alias) (spec.aliases or { });
          };
        render =
          spec: _:
          mkRustToolchains pkgs (
            {
              default = removeAttrs spec [
                "project"
                "aliases"
              ];
            }
            // spec.aliases
          );
      };

      python = {
        resolve =
          spec:
          {
            project = ".";
            sync = true;
            nativeLibs = [ ];
            variables = { };
            compiler = null;
            # Newest Apple SDK only when native wheels build; pure-Python shells skip Apple SDK / clang closures
            sdk = when (
              isDarwin && ((spec.nativeLibs or [ ]) != [ ] || (spec.compiler or null) != null)
            ) (lib.head (family pkgs "apple-sdk_")).sdkroot;
          }
          // spec;
        render =
          spec:
          { variables, ... }:
          mkPython pkgs {
            inherit
              spec
              variables
              deploymentTarget
              ;
            interpreter = interpreterFor spec.project;
            interpreters = lib.unique (map interpreterFor ([ "." ] ++ uvRoots));
            environments = (toml (at spec.project "pyproject.toml")).tool.uv.environments or null;
          };
      };

      node = {
        resolve =
          spec:
          {
            package = lib.defaultTo pkgs.local.nodejs (
              lib.mapNullable (m: pkgs."nodejs_${m}") (
                major (
                  lib.findFirst (range: range != null) "" [
                    (devEngine "runtime" "node")
                    (packageJson.engines.node or null)
                  ]
                )
              )
            );
            packageManager = lib.mapNullable (
              range:
              lib.defaultTo (lib.head (family pkgs.local "pnpm_")) (
                lib.mapNullable (m: pkgs.local."pnpm_${m}" or pkgs."pnpm_${m}") (major range)
              )
            ) pnpmRange;
          }
          // spec;
        render = spec: _: {
          packages = [ spec.package ] ++ lib.optional (spec.packageManager != null) spec.packageManager;
          path = lib.optional (exists "package.json") "${root}/node_modules/.bin";
          setup = lib.optionalAttrs (spec.packageManager != null && pnpmLock) {
            pnpm = "pnpm install --frozen-lockfile";
          };
        };
      };

      # Every JVM tool of the shell runs on its JDK, so tools parse the language level JAVA_HOME compiles
      java = {
        resolve =
          spec:
          {
            jdk = lib.head (family pkgs "jdk");
            tools = [ ];
          }
          // spec;
        render = spec: _: {
          packages = [
            spec.jdk
          ]
          ++ map (
            tool:
            tool.override (
              lib.genAttrs (lib.filter (arg: builtins.match "j(dk|re)(_headless)?" arg != null) (
                lib.attrNames (lib.functionArgs tool.override)
              )) (_: spec.jdk)
            )
          ) spec.tools;
          variables.JAVA_HOME = "${spec.jdk.home}";
        };
      };

      dotnet = {
        resolve =
          spec:
          {
            sdk = lib.defaultTo pkgs.local.dotnet-sdk (
              lib.mapNullable (
                version:
                pkgs.dotnetCorePackages."sdk_${lib.versions.major version}_${lib.versions.minor version}-bin"
              ) ((json "global.json").sdk.version or null)
            );
          }
          // spec;
        render = spec: _: {
          packages = [ spec.sdk ];
          variables = {
            DOTNET_ROOT = "${spec.sdk}/share/dotnet";
            DOTNET_CLI_TELEMETRY_OPTOUT = "1";
            DOTNET_NOLOGO = "1";
            # DOTNET_CLI_HOME matches the Home Manager session and holds userlocal workloads and NuGet's default packages folder
            DOTNET_CLI_HOME.command = ''printf %s "''${DOTNET_CLI_HOME:-''${XDG_DATA_HOME:-$HOME/.local/share}/dotnet}"'';
          }
          // lib.optionalAttrs isDarwin {
            MSBUILDDISABLENODEREUSE = "1";
            MSBUILDENABLEMULTITHREADED = "1";
          };
        };
      };

      # Native C and C++ builds: CMake, Ninja, optional vcpkg and sccache, and on macOS the clang of the selected Swift toolchain
      # `environmentPackages` are the compilers, sysroots, and libraries the shell holds, which key port and CMake ABIs
      cpp = {
        resolve =
          spec:
          {
            vcpkg = exists "vcpkg.json";
            sccache = null;
            environmentPackages = [ ];
          }
          // spec;
        render =
          spec: _:
          let
            useSccache = lib.defaultTo true spec.sccache;
            cppPackages = [
              pkgs.cmake
              pkgs.ninja
              pkgs.pkg-config
            ]
            ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc)
            ++ lib.optional spec.vcpkg pkgs.local.vcpkg
            ++ lib.optional useSccache pkgs.sccache;
            environmentId = builtins.hashString "sha256" (toString (cppPackages ++ spec.environmentPackages));
            vcpkgCaches = lib.mapAttrs (_: dir: "${cacheRoot}/vcpkg/${dir}") {
              VCPKG_DEFAULT_BINARY_CACHE = "archives";
              VCPKG_DOWNLOADS = "downloads";
              X_VCPKG_REGISTRIES_CACHE = "registries";
            };
          in
          {
            packages = spec.environmentPackages ++ cppPackages;
            variables =
              lib.optionalAttrs spec.vcpkg (
                vcpkgCaches
                // {
                  VCPKG_ROOT = pkgs.local.vcpkg.root;
                  VCPKG_FORCE_SYSTEM_BINARIES = "1";
                  # Compiler and sysroot packages alone key port ABIs, so CMake, Ninja, sccache, and vcpkg releases keep binary caches
                  VCPKG_ABI_ENVIRONMENT_ID = builtins.hashString "sha256" (toString spec.environmentPackages);
                }
              )
              // lib.optionalAttrs useSccache {
                SCCACHE_DIR = "${cacheRoot}/sccache";
              }
              # CMake refreshes its cached system environment when the C/C++ tools or the Apple SDK change
              // lib.optionalAttrs (exists "CMakePresets.json") {
                CMAKE_SYSTEM_ENVIRONMENT_ACTION = "REFRESH";
                CMAKE_SYSTEM_ENVIRONMENT_ID =
                  if isDarwin then
                    {
                      command = ''printf '%s:%s' ${environmentId} "$(/usr/bin/xcrun --sdk macosx --show-sdk-build-version 2>/dev/null)"'';
                    }
                  else
                    environmentId;
              }
              // lib.optionalAttrs isDarwin (
                {
                  CC = "/usr/bin/clang";
                  CXX = "/usr/bin/clang++";
                  # Nixpkgs LLVM tools find no macOS SDK without SDKROOT, and CMake seeds CMAKE_OSX_SYSROOT from it
                  SDKROOT.command = "/usr/bin/xcrun --sdk macosx --show-sdk-path 2>/dev/null";
                }
                // lib.optionalAttrs (deploymentTarget != null) { MACOSX_DEPLOYMENT_TARGET = deploymentTarget; }
              );
            setup =
              lib.optionalAttrs spec.vcpkg {
                vcpkg = "mkdir -p -- ${
                  lib.concatMapStringsSep " " (name: ''"''$${name}"'') (lib.attrNames vcpkgCaches)
                }";
              }
              // lib.optionalAttrs useSccache {
                sccache = ''mkdir -p -- "$SCCACHE_DIR"'';
              };
          };
      };

      # Swift toolchain bundle that xcrun, xcodebuild and the /usr/bin/swift shim select over Xcode's own on macOS
      swift = {
        resolve = spec: { toolchain = pkgs.local.swift-toolchain; } // spec;
        render =
          spec: _:
          lib.optionalAttrs isDarwin {
            variables = {
              EXTERNAL_TOOLCHAINS_DIR = "${spec.toolchain}";
              TOOLCHAINS.command = ''printf %s "$(<${spec.toolchain}/bundle-id)"'';
            };
          };
      };
    };
}
