# Language rows: `resolve` completes a slice spec from project manifests, `render` turns a shell's merged spec into fragments
{ inputs, lib }:
let
  root = "@root@";
  at = dir: name: lib.removePrefix "./" "${dir}/${name}";
  when = condition: value: lib.findFirst (_: condition) null [ value ];

  # --- [VERSIONS] -----------------------------------------------------------------------

  # npm ranges over release versions: `||` alternatives of space-separated comparators on partial versions
  satisfies =
    range: version:
    let
      holds =
        token:
        let
          m = lib.defaultTo (throw "devEnvs: unsupported version comparator ${token}") (
            builtins.match "(>=|<=|>|<|=|\\^|~)?v?([0-9]+)?([.]([0-9]+))?([.]([0-9]+))?([.]?[xX*])*(-[^+]*)?([+].*)?" token
          );
          given = map lib.toInt (lib.remove null (lib.genList (i: lib.elemAt m (2 * i + 1)) 3));
          n = lib.length given;
          release =
            parts: lib.concatMapStringsSep "." toString (parts ++ lib.genList (_: 0) (3 - lib.length parts));
          # Version below the first release past component i; a bare wildcard has no bound
          below =
            i:
            n == 0
            ||
              builtins.compareVersions version (release (lib.take i given ++ [ (lib.elemAt given i + 1) ])) < 0;
          atLeast = builtins.compareVersions version (release given) >= 0;
        in
        {
          "=" = atLeast && below (n - 1);
          ">=" = atLeast;
          ">" = !below (n - 1);
          "<" = !atLeast;
          "<=" = below (n - 1);
          "^" = atLeast && below (lib.findFirst (i: lib.elemAt given i != 0) (n - 1) (lib.range 0 (n - 1)));
          "~" = atLeast && below (lib.min 1 (n - 1));
        }
        .${lib.defaultTo "=" (lib.head m)};
    in
    lib.any (alternative: lib.all holds (lib.filter (t: t != "") (lib.splitString " " alternative))) (
      map lib.trim (lib.splitString "||" range)
    );
  newest =
    what: range: candidates:
    lib.findFirst (
      pkg: satisfies range pkg.version
    ) (throw "devEnvs: no ${what} satisfies ${range}") candidates;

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
            lib.filter
              (
                component:
                lib.elem "${dist._components.${{ "*" = host; }.${component.target} or component.target}.${component.pkg}}" selected.paths
              )
              (
                lib.concatLists (
                  lib.mapAttrsToList (
                    pkg: entry:
                    map (target: { inherit pkg target; }) (
                      lib.filter (target: target == "*" || target == host || lib.elem target selection.targets) (
                        lib.attrNames entry.target
                      )
                    )
                  ) (removeAttrs packages [ "rust" ])
                )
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
      packages = [
        pkgs.rustup
        (lib.lowPrio default.toolchain)
      ];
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

  # Source-built wheels retain compiler and native library store paths, so each build ABI owns its interpreter, uv cache and uv
  mkPython =
    pkgs:
    {
      spec,
      interpreter,
      others,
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
      abi = builtins.substring 0 24 (
        builtins.hashString "sha256" (
          builtins.toJSON {
            inherit buildVariables;
            pythons = map toString ([ interpreter ] ++ others);
          }
        )
      );
      loader = { true = "DYLD_FALLBACK_LIBRARY_PATH"; }.${lib.boolToString isDarwin} or "LD_LIBRARY_PATH";
      wrap =
        py:
        {
          false = py;
          true =
            (py.buildEnv.override {
              makeWrapperArgs = lib.optionals native (
                [ "--prefix ${loader} : ${prefix}/lib" ]
                ++ lib.optional isDarwin "--suffix ${loader} : /usr/local/lib:/lib:/usr/lib"
              );
            }).overrideAttrs
              (old: {
                name = "${old.name}-${abi}";
              });
        }
        .${lib.boolToString build};
      python = wrap interpreter;
      uv =
        {
          false = pkgs.local.uv;
          true = pkgs.symlinkJoin {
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
          };
        }
        .${lib.boolToString build};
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
      packages = [
        python
        (lib.hiPrio uv)
      ]
      ++ map (
        py:
        pkgs.linkFarm "python-${py.pythonVersion}-versioned" {
          "bin/python${py.pythonVersion}" = "${wrap py}/bin/python${py.pythonVersion}";
        }
      ) others;
      variables = {
        UV_PYTHON_PREFERENCE = "only-system";
        UV_PYTHON_DOWNLOADS = "never";
        UV_PYTHON = null;
      }
      // lib.optionalAttrs (build && builtins.isString (variables.UV_CACHE_DIR or null)) {
        UV_CACHE_DIR = "${variables.UV_CACHE_DIR}/${abi}";
      }
      // lib.optionalAttrs sync { VIRTUAL_ENV.ifDir = venv; }
      // lib.optionalAttrs (sync && spec.project != ".") { UV_PROJECT = "${root}/${spec.project}"; };
      path = lib.optional sync "${venv}/bin";
      # GC root for the linked interpreter, even when two store outputs share one hard link
      setup = lib.optionalAttrs sync {
        ${{ "." = "uv"; }.${spec.project} or (baseNameOf spec.project)} = {
          dir = spec.project;
          run = ''
            UV_PROJECT_ENVIRONMENT=.venv ${lib.getExe' uv "uv"} sync --project . --locked --no-active --all-packages --python ${lib.getExe' python "python${interpreter.pythonVersion}"}
            nix build --out-link .venv/.nix .venv/bin/python
          '';
        };
      };
    };
in
{
  inherit root when;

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

  # `exists rel` tests and `file rel` locates a project file; `slices` holds every slice of the flake
  rows =
    {
      pkgs,
      exists,
      file,
      slices,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      watch = lib.filter exists;
      json = rel: lib.optionalAttrs (exists rel) (lib.importJSON (file rel));
      toml = rel: lib.optionalAttrs (exists rel) (lib.importTOML (file rel));
      text = rel: lib.optionalString (exists rel) (builtins.readFile (file rel));
      names = lib.attrNames pkgs;
      # Packages of the numbered family `prefix<N>`, newest first
      family =
        prefix:
        map (major: pkgs."${prefix}${toString major}") (
          lib.sort (a: b: a > b) (
            map (m: lib.toInt (lib.head m)) (
              lib.remove null (map (builtins.match "${lib.escapeRegex prefix}([0-9]+)") names)
            )
          )
        );
      pythons = family "python3";
      packageJson = json "package.json";
      # package.json `devEngines` rows hold one object or a list of alternatives
      devEngine =
        field: name:
        (lib.findFirst (row: row.name or null == name) { } (
          lib.toList (packageJson.devEngines.${field} or [ ])
        )).version or null;
      pnpmLock = exists "pnpm-lock.yaml";
      pnpmRange = lib.findFirst (range: range != null) (when pnpmLock "*") [
        (lib.mapNullable (m: "^${lib.head m}") (
          builtins.match "pnpm@([^+]+).*" (packageJson.packageManager or "")
        ))
        (devEngine "packageManager" "pnpm")
        (packageJson.engines.pnpm or null)
      ];
      # SwiftPM platforms entry `.macOS(.v27)` or `.macOS("27.1")` states the macOS deployment target
      deploymentTarget = lib.mapNullable (
        m:
        lib.versions.pad 2 (
          lib.replaceStrings [ "_" ] [ "." ] (lib.findFirst (v: v != null) "" (lib.tail m))
        )
      ) (builtins.match ".*\\.macOS\\((\\.v([0-9_]+)|\"([0-9.]+)\")\\).*" (text "Package.swift"));
      interpreterFor =
        project:
        let
          inherit (inputs.pyproject-nix.lib.pep440) comparators parseVersion parseVersionConds;
          pin = lib.optional (exists (at project ".python-version")) (
            lib.head (lib.splitString "\n" (lib.trim (text (at project ".python-version"))))
          );
          requires =
            (toml (at project "uv.lock")).requires-python or (toml (at project "pyproject.toml"))
            .project.requires-python or null;
          matches =
            python:
            lib.all (version: lib.hasPrefix "${version}." "${python.version}.") pin
            && lib.all ({ op, version }: comparators.${op} (parseVersion python.version) version) (
              lib.optionals (requires != null) (parseVersionConds requires)
            );
        in
        lib.findFirst matches (throw "devEnvs: no Python satisfies ${project}") pythons;
      # Every Python project of the flake adds a versioned interpreter to each Python shell
      interpreters = lib.unique (
        map interpreterFor (
          lib.unique (lib.concatMap (s: lib.optional (s.python != null) (s.python.project or ".")) slices)
        )
      );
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
        inherit interpreters;
        resolve =
          spec:
          {
            project = ".";
            sync = true;
            nativeLibs = [ ];
            variables = { };
            compiler = null;
            # Newest Apple SDK; the deployment target keeps older macOS releases supported
            sdk = when isDarwin (lib.head (family "apple-sdk_")).sdkroot;
          }
          // spec;
        render =
          spec:
          { variables, ... }:
          let
            interpreter = interpreterFor spec.project;
          in
          mkPython pkgs {
            inherit
              spec
              interpreter
              variables
              deploymentTarget
              ;
            others = lib.remove interpreter interpreters;
            environments = (toml (at spec.project "pyproject.toml")).tool.uv.environments or null;
          }
          // {
            watches = watch (
              map (at spec.project) [
                "pyproject.toml"
                "uv.lock"
                ".python-version"
              ]
            );
          };
      };

      node = {
        resolve =
          spec:
          {
            package = newest "Node.js" (lib.findFirst (range: range != null) "*" [
              (devEngine "runtime" "node")
              (packageJson.engines.node or null)
            ]) (family "nodejs_");
            packageManager = lib.mapNullable (
              range:
              newest "pnpm" range (
                lib.sort (a: b: lib.versionOlder b.version a.version) (
                  lib.attrValues (lib.filterAttrs (name: _: builtins.match "pnpm(_[0-9]+)?" name != null) pkgs.local)
                )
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
          watches = watch [ "package.json" ];
        };
      };

      # Every JVM tool of the shell runs on its JDK, so tools parse the language level JAVA_HOME compiles
      java = {
        resolve =
          spec:
          {
            jdk = lib.head (family "jdk");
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
            MSBUILDDISABLENODEREUSE = "1";
            # DOTNET_CLI_HOME matches the Home Manager session and holds userlocal workloads and NuGet's default packages folder
            DOTNET_CLI_HOME.command = ''printf %s "''${DOTNET_CLI_HOME:-''${XDG_DATA_HOME:-$HOME/.local/share}/dotnet}"'';
          };
          watches = watch [ "global.json" ];
        };
      };

      # Native C and C++ builds: CMake and Ninja, vcpkg for a vcpkg.json manifest, the Xcode toolchain on macOS
      cpp = {
        resolve = spec: { vcpkg = exists "vcpkg.json"; } // spec;
        render =
          spec:
          { packages, ... }:
          let
            xcrun = "/usr/bin/xcrun --sdk macosx";
            environmentId = builtins.hashString "sha256" (toString packages);
            vcpkgCaches = lib.mapAttrs (_: dir: "${root}/.cache/vcpkg/${dir}") {
              VCPKG_DEFAULT_BINARY_CACHE = "archives";
              VCPKG_DOWNLOADS = "downloads";
              X_VCPKG_REGISTRIES_CACHE = "registries";
            };
          in
          {
            packages = [
              pkgs.cmake
              pkgs.ninja
              pkgs.pkg-config
            ]
            ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc)
            ++ lib.optional spec.vcpkg pkgs.local.vcpkg;
            variables =
              lib.optionalAttrs spec.vcpkg (
                vcpkgCaches
                // {
                  VCPKG_ROOT = pkgs.local.vcpkg.root;
                  VCPKG_DISABLE_METRICS = "1";
                  VCPKG_FORCE_SYSTEM_BINARIES = "1";
                }
              )
              # CMake refreshes its cached system environment when the shell's tools or the Apple SDK change
              // lib.optionalAttrs (exists "CMakePresets.json") {
                CMAKE_SYSTEM_ENVIRONMENT_ACTION = "REFRESH";
                CMAKE_SYSTEM_ENVIRONMENT_ID =
                  {
                    true.command = ''printf '%s:%s' ${environmentId} "$(${xcrun} --show-sdk-build-version 2>/dev/null)"'';
                  }
                  .${lib.boolToString isDarwin} or environmentId;
              }
              // lib.optionalAttrs isDarwin (
                {
                  CC = "/usr/bin/clang";
                  CXX = "/usr/bin/clang++";
                  SDKROOT.command = "${xcrun} --show-sdk-path 2>/dev/null || true";
                }
                // lib.optionalAttrs (deploymentTarget != null) { MACOSX_DEPLOYMENT_TARGET = deploymentTarget; }
              );
            setup = lib.optionalAttrs spec.vcpkg {
              vcpkg = "mkdir -p -- ${
                lib.concatMapStringsSep " " (name: ''"''$${name}"'') (lib.attrNames vcpkgCaches)
              }";
            };
            watches = watch [
              "CMakePresets.json"
              "vcpkg.json"
              "Package.swift"
            ];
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
              TOOLCHAINS.command = "/usr/bin/plutil -extract CFBundleIdentifier raw ${spec.toolchain}/*.xctoolchain/Info.plist";
            };
          };
      };
    };
}
