{
  cargoHome,
  inputs,
  lib,
  pkgs,
  exists ? _: false,
  projects ? _: [ ],
  relative ? lib.id,
  text ? _: "",
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
  toml = path: fromTOML (text path);
  json = path: lib.optionalAttrs (exists path) (builtins.fromJSON (text path));
  keyed =
    parse: named: path:
    let
      document = parse path;
      keys = map (lib.splitString ".") named;
    in
    {
      input = { inherit path keys; };
      value = lib.foldl' lib.recursiveUpdate { } (
        map (key: lib.setAttrByPath key (lib.getAttrFromPath key document)) (
          lib.filter (key: lib.hasAttrByPath key document) keys
        )
      );
    };
  documents = {
    cargo =
      project: keyed toml [ "build.build-dir" "build.target-dir" ] "${project}/.cargo/config.toml";
    dotnet = keyed json [ "sdk" ] "global.json";
    node = keyed json [
      "devEngines"
      "engines"
      "packageManager"
    ] "package.json";
    python =
      project:
      keyed toml [
        "project.requires-python"
        "tool.uv.environments"
        "tool.uv.workspace.members"
        "tool.uv.workspace.exclude"
      ] "${project}/pyproject.toml";
    rust = project: keyed toml [ "toolchain" ] "${project}/rust-toolchain.toml";
  };
  major = range: lib.mapNullable lib.head (builtins.match "[^0-9]*([0-9]+).*" range);
  first = lib.findFirst (value: value != null) null;
  family =
    set: prefix:
    lib.concatMap (n: lib.optional (set ? "${prefix}${toString n}") set."${prefix}${toString n}") (
      lib.reverseList (lib.range 1 99)
    );
  deploymentTarget = lib.mapNullable (found: "${lib.head found}.0") (
    builtins.match ".*platforms:[^]]*\\.macOS\\(\\.v([0-9]+)\\).*" (
      lib.optionalString isDarwin (text "Package.swift")
    )
  );
  appleManifest = lib.optional isDarwin {
    path = "Package.swift";
    pattern = "platforms:[^\\]]*\\.macOS\\(\\.v([0-9]+)\\)";
  };
in
{

  # --- [CPP] ----------------------------------------------------------------------------

  cpp = {
    manifests = [
      "CMakeLists.txt"
      "CMakePresets.json"
    ];
    local = {
      clang-tidy = [ ];
      clang-tidy-cache = [ ];
      clangd = [ ];
      cmake = [ ];
      ninja = [ ];
    };
    sandbox = _: { checkers = [ pkgs.local.ctcache ]; };
    launchers =
      platform:
      map (lang: "CMAKE_${lang}_COMPILER_LAUNCHER") (
        [
          "C"
          "CXX"
        ]
        ++ lib.optionals platform.isDarwin [
          "OBJC"
          "OBJCXX"
        ]
      );
    defaults = _: {
      vcpkg = exists "vcpkg.json";
      environmentPackages = [ ];
      environmentIdentity = [ ];
    };
    render =
      spec:
      let
        abiPackages = [ pkgs.local.cmake ] ++ spec.environmentPackages;
        packages =
          abiPackages
          ++ [
            pkgs.ninja
            pkgs.pkg-config
          ]
          ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc)
          ++ lib.optional spec.vcpkg pkgs.local.vcpkg;
        identity = builtins.hashString "sha256" (toString (packages ++ spec.environmentIdentity));
        caches = lib.mapAttrs (_: folder: "$XDG_CACHE_HOME/vcpkg/${folder}") {
          VCPKG_DEFAULT_BINARY_CACHE = "archives";
          VCPKG_DOWNLOADS = "downloads";
          X_VCPKG_REGISTRIES_CACHE = "registries";
        };
      in
      {
        inherit packages;
        drivers = [
          pkgs.local.cmake
          pkgs.ninja
        ]
        ++ lib.optionals (lib.elem pkgs.local.llvm-sysroot spec.environmentPackages) [
          "clang-tidy"
          "clangd"
        ];
        read = appleManifest;
        find = [
          "CMakePresets.json"
          "vcpkg.json"
        ];
        variables =
          lib.optionalAttrs spec.vcpkg (
            caches
            // {
              VCPKG_ROOT = pkgs.local.vcpkg.root;
              VCPKG_FORCE_SYSTEM_BINARIES = "1";
              VCPKG_ABI_ENVIRONMENT_ID = builtins.hashString "sha256" (toString abiPackages);
            }
          )
          // lib.optionalAttrs (exists "CMakePresets.json") {
            CMAKE_SYSTEM_ENVIRONMENT_ACTION = "REFRESH";
            CMAKE_SYSTEM_ENVIRONMENT_ID =
              identity
              + lib.optionalString isDarwin ":$(/usr/bin/xcrun --sdk macosx --show-sdk-build-version):\${MACOSX_DEPLOYMENT_TARGET-}";
          }
          // lib.optionalAttrs isDarwin {
            CC = "/usr/bin/clang";
            CXX = "/usr/bin/clang++";
            SDKROOT = "$(/usr/bin/xcrun --sdk macosx --show-sdk-path)";
            MACOSX_DEPLOYMENT_TARGET = deploymentTarget;
          };
        setup = lib.optionalAttrs spec.vcpkg {
          vcpkg.run = "mkdir -p -- ${
            lib.concatMapStringsSep " " (name: ''"${"$"}${name}"'') (lib.attrNames caches)
          }";
        };
      };
  };

  # --- [DOTNET] -------------------------------------------------------------------------

  dotnet = {
    manifests = [ "global.json" ];
    sandbox = _: {
      stores = lib.optional (exists "Directory.Packages.props") "$XDG_CACHE_HOME/nuget/packages";
      variables = {
        NUGET_HTTP_CACHE_PATH = "$XDG_CACHE_HOME/nuget/http-cache";
        NUGET_PACKAGES = "$XDG_CACHE_HOME/nuget/packages";
        NUGET_PLUGINS_CACHE_PATH = "$XDG_CACHE_HOME/nuget/plugins-cache";
        NUGET_SCRATCH = "$XDG_CACHE_HOME/nuget/scratch";
      };
    };
    local.dotnet = [
      "--info"
      "--list-sdks"
    ];
    defaults = _: {
      sdk = lib.defaultTo pkgs.local.dotnet-sdk (
        lib.mapNullable (
          version:
          pkgs.dotnetCorePackages."sdk_${lib.versions.major version}_${lib.versions.minor version}-bin"
        ) (documents.dotnet.value.sdk.version or null)
      );
    };
    render = spec: {
      read = [ documents.dotnet.input ];
      find = [ "Directory.Packages.props" ];
      packages = [ spec.sdk ];
      drivers = [ spec.sdk ];
      variables = {
        DOTNET_ROOT = "${spec.sdk}/share/dotnet";
        DOTNET_CLI_TELEMETRY_OPTOUT = "1";
        DOTNET_CLI_USE_MSBUILD_SERVER = "0";
        DOTNET_NOLOGO = "1";
        LANGUAGE = null;
      }
      // lib.optionalAttrs isDarwin { MSBUILDDISABLENODEREUSE = "1"; };
      setup = lib.optionalAttrs (exists "Directory.Packages.props") {
        nuget-config.run = ''
          config=''${DOTNET_CLI_HOME:-$HOME}/.nuget/NuGet/config/machine.config
          [[ -e $config ]] || {
            mkdir -p -- "''${config%/*}"
            printf '<?xml version="1.0" encoding="utf-8"?>\n<configuration><config><add key="globalPackagesFolder" value="%s/nuget/packages"/></config></configuration>\n' "$XDG_CACHE_HOME" >"$config"
          }
        '';
      };
    };
  };

  # --- [JAVA] ---------------------------------------------------------------------------

  java = {
    manifests = [
      "build.gradle.kts"
      "pom.xml"
    ];
    defaults = _: {
      jdk = lib.head (family pkgs "jdk");
      tools = [ ];
    };
    render = spec: {
      packages = [
        spec.jdk
      ]
      ++ map (
        tool:
        tool.override (
          lib.genAttrs (lib.filter (arg: builtins.match "j(dk|re)[0-9]*(_headless)?" arg != null) (
            lib.attrNames (lib.functionArgs tool.override)
          )) (_: spec.jdk // { jre = spec.jdk; })
        )
      ) spec.tools;
      variables.JAVA_HOME = "${spec.jdk.home}";
    };
  };

  # --- [NODE] ---------------------------------------------------------------------------

  node =
    let
      manifest = documents.node.value;
      engine =
        field: name:
        (lib.findFirst (row: row.name or null == name) { } (
          lib.toList (manifest.devEngines.${field} or [ ])
        )).version or null;
      locked = exists "pnpm-lock.yaml";
      pnpm = first [
        (lib.mapNullable lib.head (builtins.match "pnpm@(.+)" (manifest.packageManager or "")))
        (engine "packageManager" "pnpm")
        (manifest.engines.pnpm or null)
        (if locked then "" else null)
      ];
      settings.PNPM_CONFIG_MANAGE_PACKAGE_MANAGER_VERSIONS = "false";
      store = "$XDG_CACHE_HOME/pnpm";
      modules = "flakenv exec -- pnpm --recursive list --depth -1 --json | jq --raw-output0 '.[].path + \"/node_modules\"'";
    in
    {
      inherit settings;
      sandbox =
        spec:
        lib.optionalAttrs (spec.packageManager != null && locked) {
          stores = [ store ];
          locks = [
            "pnpm-lock.yaml"
            "pnpm-workspace.yaml"
            ":(glob)**/package.json"
            ":(glob)**/*.patch"
          ];
          programs = [
            "npx"
            "tsc"
          ]
          ++ lib.optional isLinux "oxlint";
          setup = [ "pnpm" ];
          variables.pnpm_config_store_dir = "${store}/store";
          warm = [ "pnpm store prune" ];
          shards = {
            "playwright test" = [
              "--shard=<index>/<count>"
              "--pass-with-no-tests"
            ];
            "vitest run" = [
              "--shard=<index>/<count>"
              "--passWithNoTests"
            ];
          };
          check = ''
            test -d node_modules && ${modules} |
              xargs -0 -r sh -c 'find "$@" -maxdepth 2 -type l -lname "*''${pnpm_config_store_dir#"$HOME"}/*" -print0 2>/dev/null' sh |
              while IFS= read -r -d "" link; do test -f "$link/package.json" || exit 1; done
          '';
          repair = "${modules} | xargs -0 -r rm -rf --";
        };
      manifests = [ "package.json" ];
      local = {
        nx = [
          "graph"
          "list"
          "report"
          "show"
        ];
        pnpm = [
          "config"
          "install --lockfile-only"
          "view"
        ];
      };
      defaults = _: {
        package = lib.defaultTo pkgs.local.nodejs (
          lib.mapNullable (found: pkgs."nodejs_${found}") (
            major (
              lib.defaultTo "" (first [
                (engine "runtime" "node")
                (manifest.engines.node or null)
              ])
            )
          )
        );
        packageManager = lib.mapNullable (
          range:
          lib.defaultTo (lib.head (family pkgs.local "pnpm_")) (
            lib.mapNullable (
              found:
              {
                ${lib.versions.major pkgs.local.pnpm.version} = pkgs.local.pnpm;
              }
              .${found} or pkgs.local."pnpm_${found}" or pkgs."pnpm_${found}"
            ) (major range)
          )
        ) pnpm;
      };
      render = spec: rec {
        read = [ documents.node.input ];
        find = [ "pnpm-lock.yaml" ];
        packages = [ spec.package ] ++ drivers;
        drivers = lib.optional (spec.packageManager != null) spec.packageManager;
        path = lib.optional (exists "package.json") "$PRJ_ROOT/node_modules/.bin";
        variables = lib.optionalAttrs (spec.packageManager != null) settings;
        setup = lib.optionalAttrs (spec.packageManager != null && locked) {
          pnpm.run = "${lib.getExe spec.packageManager} install --frozen-lockfile";
        };
      };
    };

  # --- [PYTHON] -------------------------------------------------------------------------

  python =
    let
      inherit (inputs.pyproject-nix.lib) pep440 pep508;
      nativeCache = "uv-abi";
      step = project: { "." = "uv"; }.${project} or (baseNameOf project);
      interpreterFor =
        project:
        let
          pin = lib.optional (exists "${project}/.python-version") (
            lib.head (lib.splitString "\n" (lib.trim (text "${project}/.python-version")))
          );
          constraints = lib.concatMap pep440.parseVersionConds (
            lib.toList ((documents.python project).value.project.requires-python or [ ])
          );
          explicit = pin != [ ] || lib.any (spec: spec.version.pre != null) constraints;
          satisfies =
            python:
            let
              version = pep440.parseVersion python.version;
            in
            lib.all (prefix: lib.hasPrefix "${prefix}." "${python.version}.") pin
            && lib.all (bound: pep440.comparators.${bound.op} version bound.version) constraints
            && (explicit || version.pre == null);
        in
        lib.findFirst satisfies (throw "devEnvs: no Python satisfies ${project}") (family pkgs "python3");
    in
    {
      inherit nativeCache;
      pyproject = documents.python;
      manifests = [ "pyproject.toml" ];
      sandbox =
        spec:
        lib.optionalAttrs (spec.sync && exists "${spec.project}/uv.lock") {
          stores = [ "$PWD/${relative "${spec.project}/.venv"}" ];
          locks =
            let
              workspace = (documents.python spec.project).value.tool.uv.workspace or { };
              path = file: relative "${spec.project}/${file}";
              manifest = member: path "${member}/pyproject.toml";
            in
            map path [
              "uv.lock"
              "pyproject.toml"
              ".python-version"
              "uv.toml"
            ]
            ++ map (member: ":(glob)${manifest member}") (workspace.members or [ ])
            ++ map (exclude: ":(exclude)${manifest exclude}") (workspace.exclude or [ ]);
          programs = [ "pytest" ];
          setup = [ (step spec.project) ];
          checkers = [ pkgs.local.ty ];
          variables = {
            UV_LINK_MODE = "copy";
            UV_NO_CACHE = "1";
          };
          check = "test -x ${relative "${spec.project}/.venv"}/bin/python";
        };
      local.uv = [
        "export"
        "lock"
        "run --script"
        "tool"
        "tree"
      ];
      defaults = _: {
        project = ".";
        sync = true;
        nativeLibs = [ ];
        variables = { };
        compiler = null;
        sdk = null;
      };
      render =
        spec:
        let
          interpreter = interpreterFor spec.project;
          native = spec.nativeLibs != [ ];
          sdk =
            if spec.sdk != null || !isDarwin || !(native || spec.compiler != null) then
              spec.sdk
            else
              (lib.head (family pkgs "apple-sdk_")).sdkroot;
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
            // lib.optionalAttrs (sdk != null) { SDKROOT = "${sdk}"; };
          build = native || spec.compiler != null || sdk != null || spec.variables != { };
          abi = builtins.substring 0 24 (
            builtins.hashString "sha256" (
              builtins.toJSON {
                inherit buildVariables deploymentTarget;
              }
            )
          );
          loader = if isDarwin then "DYLD_FALLBACK_LIBRARY_PATH" else "LD_LIBRARY_PATH";
          wrap =
            python:
            if build then
              (python.buildEnv.override {
                makeWrapperArgs = lib.optionals native (
                  [ "--prefix ${loader} : ${prefix}/lib" ]
                  ++ lib.optional isDarwin "--suffix ${loader} : /usr/local/lib:/lib:/usr/lib"
                );
              }).overrideAttrs
                (old: {
                  name = "${old.name}-${abi}";
                })
            else
              python;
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
          environments = (documents.python spec.project).value.tool.uv.environments or null;
          sync =
            spec.sync
            && (
              environments == null
              || lib.any (
                marker: pep508.evalMarkers (pep508.mkEnviron interpreter) (pep508.parseMarkers marker)
              ) environments
            );
          venv = relative "${spec.project}/.venv";
          command = lib.getExe' uv "uv";
          siblings = projects "python";
          locked = lib.filter (project: exists "${project}/uv.lock") siblings;
        in
        {
          read =
            lib.concatMap (project: [
              (documents.python project).input
              "${project}/.python-version"
            ]) (lib.unique ([ spec.project ] ++ locked))
            ++ lib.optionals build appleManifest;
          find = map (project: "${project}/uv.lock") siblings;
          drivers = [ pkgs.local.uv ];
          packages = [
            python
            (lib.hiPrio uv)
          ]
          ++
            map
              (
                other:
                pkgs.linkFarm "python${other.pythonVersion}" {
                  "bin/python${other.pythonVersion}" = lib.getExe' (wrap other) "python${other.pythonVersion}";
                }
              )
              (
                lib.filter (other: other.pythonVersion != interpreter.pythonVersion) (
                  lib.unique (map interpreterFor locked)
                )
              );
          variables = {
            UV_PYTHON_PREFERENCE = "only-system";
          }
          // lib.optionalAttrs (build && deploymentTarget != null) {
            MACOSX_DEPLOYMENT_TARGET = deploymentTarget;
          }
          // lib.optionalAttrs build {
            UV_CACHE_DIR = "$XDG_CACHE_HOME/${nativeCache}/${baseNameOf "${python}"}";
          }
          // lib.optionalAttrs sync {
            VIRTUAL_ENV = "$([[ ! -d $PRJ_ROOT/${venv} ]] || printf %s \"$PRJ_ROOT/${venv}\")";
          }
          // lib.optionalAttrs (sync && spec.project != ".") { UV_PROJECT = "$PRJ_ROOT/${spec.project}"; };
          path = lib.optional sync "$PRJ_ROOT/${venv}/bin";
          setup = lib.optionalAttrs sync {
            ${step spec.project} = {
              dir = spec.project;
              run = ''
                export UV_PROJECT_ENVIRONMENT=.venv UV_PYTHON=${lib.getExe' python "python${interpreter.pythonVersion}"}
                [[ ! -f .venv/pyvenv.cfg || $(readlink .venv/bin/python) == "$UV_PYTHON" ]] || ${command} venv --project . --clear .venv
                ${command} sync --project . --locked --no-active --all-packages
                nix build --out-link .venv/.nix .venv/bin/python
              '';
            };
          };
        };
    };

  # --- [RUST] ---------------------------------------------------------------------------

  rust = {
    manifests = [
      "Cargo.toml"
      "rust-toolchain.toml"
    ];
    local.cargo = [
      "add"
      "config"
      "fmt"
      "metadata"
      "remove"
      "tree"
      "update"
    ];
    sandbox =
      spec:
      let
        build = (documents.cargo spec.project).value.build or { };
        buildFolder = build.build-dir or null;
      in
      lib.optionalAttrs (exists "${spec.project}/Cargo.lock") {
        stores = [ cargoHome ];
        outputs = lib.optional (buildFolder != null) (
          lib.replaceStrings [ "{workspace-root}" ] [ "$PWD" ] buildFolder
        );
        discards = lib.optional (buildFolder != null) (
          "$PWD/" + relative "${spec.project}/${build.target-dir or "target"}"
        );
        warm = [ "cargo fetch --locked" ];
        warmVariables.CARGO_BUILD_WARNINGS = "warn";
        shards = {
          "cargo mutants" = [
            "--shard"
            "<index>/<count>"
          ];
          "cargo nextest run" = [
            "--partition=slice:<index>/<count>"
            "--no-tests=pass"
          ];
        };
      };
    launchers = _: [ "RUSTC_WRAPPER" ];
    defaults =
      spec:
      {
        project = ".";
        profile = "minimal";
        components = [ ];
        targets = [ ];
      }
      // (documents.rust (spec.project or ".")).value.toolchain or {
        channel = "stable";
      };
    render =
      spec:
      let
        selection = removeAttrs spec [ "project" ];
        host = pkgs.stdenv.hostPlatform.rust.rustcTarget;
        rustBin = inputs.rust-overlay.lib.mkRustBin { } pkgs.buildPackages;
        generate = (pkgs.formats.toml { }).generate;
        name = "${lib.removeSuffix "-${host}" selection.channel}-${host}";
        manifest = rustBin._internal.selectManifest { inherit (selection) channel; };
        dist = rustBin._internal.toolchainFromManifest manifest;
        selected =
          ((rustBin.fromRustupToolchain selection).override { enableLibsecret = false; }).overrideAttrs
            (old: {
              nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ lib.optional isLinux pkgs.patchelf;
              paths = lib.subtractLists (map (target: toString (dist._components.${target}.rustc-dev or "")) (
                lib.remove host selection.targets
              )) old.paths;
              buildCommand =
                old.buildCommand
                + lib.optionalString isLinux ''
                  shopt -s nullglob
                  for file in "$out"/bin/{rustc,rustdoc,miri,.cargo-miri-wrapped,cargo-clippy,clippy-driver} "$out"/lib/{,rustlib/*/lib/}librustc_driver*.so; do
                    [[ -f $file ]] || continue
                    rpath=$(patchelf --print-rpath "$file")
                    patchelf --set-rpath "\$ORIGIN/$(realpath --relative-to="''${file%/*}" "$out/lib")''${rpath#"$out/lib"}" "$file"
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
        toolchain = pkgs.symlinkJoin {
          name = "rustup-${name}";
          paths = [ selected ];
          postBuild = ''
            ln -s ${
              generate "multirust-channel-manifest.toml" {
                manifest-version = "2";
                inherit (manifest) date renames profiles;
                pkg = lib.recursiveUpdate packages {
                  rust.target.${host}.extensions =
                    lib.subtractLists packages.rust.target.${host}.components
                      installed;
                };
              }
            } "$out/lib/rustlib/multirust-channel-manifest.toml"
            ln -s ${
              generate "multirust-config.toml" {
                config_version = "1";
                components = installed;
              }
            } "$out/lib/rustlib/multirust-config.toml"
          '';
        };
      in
      {
        read = map (document: (document spec.project).input) [
          documents.rust
          documents.cargo
        ];
        find = [ "${spec.project}/Cargo.lock" ];
        drivers = [ selected.availableComponents.cargo ];
        basedirs = [
          "\${CARGO_HOME:-$HOME/.cargo}"
          "${selected}"
        ];
        packages = [
          pkgs.rustup
          (lib.lowPrio toolchain)
        ]
        ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc);
        setup = lib.optionalAttrs isLinux {
          cargo-home.run = ''[[ -d $CARGO_HOME ]] || sudo install -d -o "$UID" -g "$GROUPS" -- "$CARGO_HOME"'';
        };
        variables = {
          RUST_BACKTRACE = "1";
          RUST_LIB_BACKTRACE = "0";
          RUSTUP_HOME = "${pkgs.linkFarm "rustup-home" {
            "settings.toml" = generate "settings.toml" {
              version = "12";
              default_toolchain = name;
              auto_self_update = "disable";
            };
            "toolchains/${name}" = toolchain;
          }}";
          RUSTUP_AUTO_INSTALL = "0";
          RUSTUP_TOOLCHAIN = name;
        }
        // lib.optionalAttrs isLinux { CARGO_HOME = cargoHome; }
        // lib.optionalAttrs (lib.any (component: component.pkg == "rust-src") installed) {
          RUST_SRC_PATH = "${toolchain}/lib/rustlib/src/rust/library";
        };
      };
  };

  # --- [SWIFT] --------------------------------------------------------------------------

  swift = {
    manifests = [ "Package.swift" ];
    local = {
      swift = [
        "format"
        "package dump-package"
      ];
      swiftc = [ ];
    };
    defaults = _: { toolchain = pkgs.local.swift-toolchain; };
    render =
      spec:
      {
        darwin.variables = {
          EXTERNAL_TOOLCHAINS_DIR = "${spec.toolchain}";
          TOOLCHAINS = ''$(<"$EXTERNAL_TOOLCHAINS_DIR/bundle-id")'';
        };
        linux = {
          drivers = [
            spec.toolchain
            "swiftc"
          ];
          packages = [ (lib.lowPrio spec.toolchain) ];
          inherit (spec.toolchain) libraries;
          variables = {
            SDKROOT = "$([[ -e /usr/include/unistd.h ]] || printf %s ${
              pkgs.linkFarm "swift-sdk" {
                usr = pkgs.symlinkJoin {
                  name = "swift-sdk-usr";
                  paths = [
                    pkgs.stdenv.cc.libc_dev
                    pkgs.stdenv.cc.libc_lib
                    pkgs.stdenv.cc.cc
                    pkgs.stdenv.cc.cc.lib
                    pkgs.binutils-unwrapped
                  ];
                  postBuild = ''ln -s ${spec.toolchain}/lib/swift "$out/lib/swift"'';
                };
              }
            })";
          };
        };
      }
      .${pkgs.stdenv.hostPlatform.parsed.kernel.name};
  };
}
