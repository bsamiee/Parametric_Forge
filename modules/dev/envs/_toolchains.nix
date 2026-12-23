{
  checkoutCache,
  inputs,
  lib,
}:
let
  root = "@root@";
  userCache = "@cache@";
  cacheRoot = "${root}/${checkoutCache}";
  at = dir: name: lib.removePrefix "./" "${dir}/${name}";
  when = condition: value: if condition then value else null;

  major = range: lib.mapNullable lib.head (builtins.match "[^0-9]*([0-9]+).*" range);

  # --- [RUST] ---------------------------------------------------------------------------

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
          selected =
            ((rustBin.fromRustupToolchain selection).override { enableLibsecret = false; }).overrideAttrs
              (old: {
                paths = lib.subtractLists (map (target: toString (dist._components.${target}.rustc-dev or "")) (
                  lib.remove host selection.targets
                )) old.paths;
                buildCommand =
                  old.buildCommand
                  + lib.optionalString pkgs.stdenv.hostPlatform.isLinux ''
                    for driver in "$out"/lib/librustc_driver-*.so; do
                      rpath=$(patchelf --print-rpath "$driver")
                      patchelf --set-rpath "\$ORIGIN''${rpath#"$out/lib"}" "$driver"
                    done
                  '';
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

  abiOf = attrs: builtins.substring 0 24 (builtins.hashString "sha256" (builtins.toJSON attrs));

  uvCache =
    uv: variables: key:
    lib.optionalAttrs (builtins.isString (variables.UV_CACHE_DIR or null)) {
      UV_CACHE_DIR = {
        dir = variables.UV_CACHE_DIR;
        inherit key;
        retire = ''${lib.getExe' uv "uv"} cache clean --quiet --cache-dir "$1"'';
      };
    };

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
        ${lib.getExe pkgs.fd} --follow --type executable --full-path --glob '**/bin/*-config' --max-depth 2 ${prefix} \
          --exec-batch ln -s -t "$out/bin"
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
      abi = abiOf (lib.optionalAttrs build { inherit buildVariables; });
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
      entry_probes = lib.optional sync (at spec.project ".venv");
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
    userCache
    uvCache
    when
    ;

  darwinApplications = applications: {
    rhino = "${applications.rhino.path}/Contents/Resources/bin";
    blender = "${applications.blender.path}/Contents/MacOS/Blender";
  };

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

  rows =
    {
      pkgs,
      exists,
      file,
      routed,
    }:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
      json = rel: lib.optionalAttrs (exists rel) (lib.importJSON (file rel));
      toml = rel: lib.optionalAttrs (exists rel) (lib.importTOML (file rel));
      text = rel: lib.optionalString (exists rel) (builtins.readFile (file rel));
      family =
        set: prefix:
        lib.concatMap (n: lib.optional (set ? "${prefix}${toString n}") set."${prefix}${toString n}") (
          lib.reverseList (lib.range 1 99)
        );
      pythons = family pkgs "python3";
      packageJson = json "package.json";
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
      deploymentTarget = lib.mapNullable (
        m:
        lib.versions.pad 2 (
          lib.replaceStrings [ "_" ] [ "." ] (lib.findFirst (v: v != null) "" (lib.tail m))
        )
      ) (builtins.match ".*\\.macOS\\((\\.v([0-9_]+)|\"([0-9.]+)\")\\).*" packageSwiftCode);
      uvRoots = lib.filter (prefix: exists (at prefix "uv.lock")) routed;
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
          {
            route_watches = [ (at spec.project "rust-toolchain.toml") ];
          }
          // mkRustToolchains pkgs (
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
            sdk = when (
              isDarwin && ((spec.nativeLibs or [ ]) != [ ] || (spec.compiler or null) != null)
            ) (lib.head (family pkgs "apple-sdk_")).sdkroot;
          }
          // spec;
        render =
          spec:
          { variables, ... }:
          {
            route_watches =
              lib.concatMap
                (project: [
                  (at project ".python-version")
                  (at project "pyproject.toml")
                ])
                (
                  [
                    "."
                    spec.project
                  ]
                  ++ uvRoots
                )
              ++ lib.optional isDarwin "Package.swift";
            route_probes = map (prefix: at prefix "uv.lock") routed;
          }
          // mkPython pkgs {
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
                lib.mapNullable (
                  m:
                  {
                    ${lib.versions.major pkgs.local.pnpm.version} = pkgs.local.pnpm;
                  }
                  .${m} or pkgs.local."pnpm_${m}" or pkgs."pnpm_${m}"
                ) (major range)
              )
            ) pnpmRange;
          }
          // spec;
        render = spec: _: {
          route_watches = [ "package.json" ];
          route_probes = [ "pnpm-lock.yaml" ];
          packages = [ spec.package ] ++ lib.optional (spec.packageManager != null) spec.packageManager;
          path = lib.optional (exists "package.json") "${root}/node_modules/.bin";
          setup = lib.optionalAttrs (spec.packageManager != null && pnpmLock) {
            pnpm = "pnpm install --frozen-lockfile && pnpm run --if-present prepare";
          };
        };
      };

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
          route_watches = [ "global.json" ];
          packages = [ spec.sdk ];
          variables = {
            DOTNET_ROOT = "${spec.sdk}/share/dotnet";
            DOTNET_CLI_TELEMETRY_OPTOUT = "1";
            DOTNET_NOLOGO = "1";
            DOTNET_CLI_HOME.command = ''printf %s "''${DOTNET_CLI_HOME:-''${XDG_DATA_HOME:-$HOME/.local/share}/dotnet}"'';
          }
          // lib.optionalAttrs isDarwin { MSBUILDDISABLENODEREUSE = "1"; };
        };
      };

      cpp = {
        resolve =
          spec:
          {
            vcpkg = exists "vcpkg.json";
            environmentPackages = [ ];
            environmentIdentity = [ ];
          }
          // spec;
        render =
          spec: _:
          let
            abiPackages = [ pkgs.local.cmake ] ++ spec.environmentPackages;
            cppPackages =
              abiPackages
              ++ [
                pkgs.ninja
                pkgs.pkg-config
              ]
              ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc)
              ++ lib.optional spec.vcpkg pkgs.local.vcpkg;
            environmentId = builtins.hashString "sha256" (toString (cppPackages ++ spec.environmentIdentity));
            developerDir = "/var/db/xcode_select_link";
            vcpkgCaches = lib.mapAttrs (_: dir: "${userCache}/vcpkg/${dir}") {
              VCPKG_DEFAULT_BINARY_CACHE = "archives";
              VCPKG_DOWNLOADS = "downloads";
              X_VCPKG_REGISTRIES_CACHE = "registries";
            };
          in
          {
            packages =
              cppPackages
              ++ lib.optionals (spec.vcpkg && isLinux) [
                pkgs.unzip
                pkgs.zip
              ];
            route_watches = lib.optional isDarwin "Package.swift";
            route_probes = [
              "CMakePresets.json"
              "vcpkg.json"
            ];
            entry_probes = lib.optionals isDarwin [
              "/Applications/Xcode.app/Contents/version.plist"
              developerDir
              "${developerDir}/../version.plist"
              "${developerDir}/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/SDKSettings.plist"
            ];
            variables =
              lib.optionalAttrs spec.vcpkg (
                vcpkgCaches
                // {
                  VCPKG_ROOT = pkgs.local.vcpkg.root;
                  VCPKG_FORCE_SYSTEM_BINARIES = "1";
                  VCPKG_ABI_ENVIRONMENT_ID = builtins.hashString "sha256" (toString abiPackages);
                }
              )
              // lib.optionalAttrs (exists "CMakePresets.json") {
                TOOLCHAIN_LTO_CACHE_DIR = "${userCache}/llvm/lto";
                CMAKE_SYSTEM_ENVIRONMENT_ACTION = "REFRESH";
                CMAKE_SYSTEM_ENVIRONMENT_ID.command = ''
                  printf '%s' ${environmentId}${lib.optionalString isDarwin ''":$(/usr/bin/plutil -extract ProductBuildVersion raw "''${SDKROOT:?}/System/Library/CoreServices/SystemVersion.plist"):''${MACOSX_DEPLOYMENT_TARGET-}"''}":''${CMAKE_C_COMPILER_LAUNCHER-},''${CMAKE_CXX_COMPILER_LAUNCHER-},''${CMAKE_OBJC_COMPILER_LAUNCHER-},''${CMAKE_OBJCXX_COMPILER_LAUNCHER-}"
                '';
              }
              // lib.optionalAttrs isDarwin (
                {
                  CC = "/usr/bin/clang";
                  CXX = "/usr/bin/clang++";
                  SDKROOT.command = "/usr/bin/xcrun --sdk macosx --show-sdk-path";
                }
                // lib.optionalAttrs (deploymentTarget != null) { MACOSX_DEPLOYMENT_TARGET = deploymentTarget; }
              );
            setup = lib.optionalAttrs spec.vcpkg {
              vcpkg = "mkdir -p -- ${
                lib.concatMapStringsSep " " (name: ''"''$${name}"'') (lib.attrNames vcpkgCaches)
              }";
            };
          };
      };

      compilerCache = {
        resolve =
          spec:
          {
            languages = [
              "C"
              "CXX"
              "OBJC"
              "OBJCXX"
            ];
          }
          // spec;
        render =
          spec: _:
          let
            program = pkgs.local.sccache.meta.mainProgram;
            remoteBackends = [
              "SCCACHE_AZURE_BLOB_CONTAINER"
              "SCCACHE_BUCKET"
              "SCCACHE_COS_BUCKET"
              "SCCACHE_GCS_BUCKET"
              "SCCACHE_MEMCACHED"
              "SCCACHE_MEMCACHED_ENDPOINT"
              "SCCACHE_OSS_BUCKET"
              "SCCACHE_REDIS"
              "SCCACHE_REDIS_CLUSTER_ENDPOINTS"
              "SCCACHE_REDIS_ENDPOINT"
              "SCCACHE_WEBDAV_ENDPOINT"
            ];
            active = {
              inputs = [
                "CI"
                "SCCACHE_GHA_ENABLED"
              ]
              ++ remoteBackends;
              command = "[[ \${CI-} =~ ^(0|[Ff][Aa][Ll][Ss][Ee])?$ || \${SCCACHE_GHA_ENABLED-} =~ ^([Tt][Rr][Uu][Ee]|[Oo][Nn]|1)$ || -n ${
                lib.concatMapStrings (name: "\${${name}-}") remoteBackends
              } ]] && printf %s ${program}";
            };
          in
          {
            packages = [ pkgs.local.sccache ];
            variables = {
              RUSTC_WRAPPER = active;
              SCCACHE_ALLOW_INCREMENTAL = "1";
              SCCACHE_CACHE_MULTIARCH = "1";
              SCCACHE_IGNORE_SERVER_IO_ERROR = "1";
              SCCACHE_BASEDIRS = root;
              SCCACHE_BASEDIRS_VERBATIM_ENV_DEPS = "CARGO_MANIFEST_DIR,CARGO_MANIFEST_PATH";
              SCCACHE_CACHE_PROC_MACROS = "1";
            }
            // lib.genAttrs (map (language: "CMAKE_${language}_COMPILER_LAUNCHER") spec.languages) (_: active)
            // lib.optionalAttrs isLinux (
              lib.mapAttrs
                (_: value: {
                  command = "[[ -e \"\${XDG_CONFIG_HOME:-$HOME/.config}/sccache/config\" ]] || ${value}";
                })
                {
                  SCCACHE_DIR = "printf %s \"\${XDG_CACHE_HOME:-$HOME/.cache}/sccache\"";
                  SCCACHE_CACHE_SIZE = "{ free=$(${lib.getExe' pkgs.coreutils "df"} --output=avail -k -- \"$HOME\") && printf %sK $((\${free##*[^0-9]} / 4)); }";
                }
            );
          };
      };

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
