{
  exists,
  inputs,
  lib,
  pins,
  pkgs,
  projects,
  relative,
  text,
}:
let
  inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux;
  toml = path: fromTOML (text path);
  json = path: lib.optionalAttrs (exists path) (builtins.fromJSON (text path));
  major = range: lib.mapNullable lib.head (builtins.match "[^0-9]*([0-9]+).*" range);
  first = lib.findFirst (value: value != null) null;
  family =
    set: prefix:
    lib.concatMap (n: lib.optional (set ? "${prefix}${toString n}") set."${prefix}${toString n}") (
      lib.reverseList (lib.range 1 99)
    );
  deploymentTarget =
    lib.mapNullable
      (found: lib.versions.pad 2 (lib.replaceStrings [ "_" ] [ "." ] (first (lib.tail found))))
      (builtins.match ".*\n[^/*\n]*[.]macOS[(]([.]v([0-9_]+)|\"([0-9.]+)\")[)].*" (text "Package.swift"));
in
{

  # --- [AST_GREP] -----------------------------------------------------------------------

  ast-grep = {
    manifests = [ "sgconfig.yml" ];
    defaults = _: { grammars = null; };
    render =
      { grammars }:
      let
        libraries = lib.filter lib.isList (
          builtins.split "([^[:space:]]+)/([A-Za-z0-9_-]+)[.]so" (text "sgconfig.yml")
        );
        grammar =
          language:
          let
            name = "tree-sitter-${language}";
            upstream = pkgs.tree-sitter.grammars.${name};
          in
          if grammars != null && builtins.pathExists (grammars + "/${language}.js") then
            (pkgs.tree-sitter.buildGrammar {
              inherit language;
              inherit (upstream) version src;
            }).overrideAttrs
              (old: {
                nativeBuildInputs = old.nativeBuildInputs ++ [
                  pkgs.tree-sitter
                  pkgs.local.nodejs
                ];
                preBuild = "tree-sitter generate -o src ${lib.escapeShellArg "${grammars + "/${language}.js"}"}";
              })
          else if pins ? ${name} then
            pkgs.tree-sitter.buildGrammar {
              inherit language;
              inherit (pins.${name}) version;
              src = pkgs.fetchzip {
                inherit (pins.${name}) url hash;
                stripRoot = false;
              };
            }
          else
            pkgs.tree-sitter-grammars.${name};
        built = pkgs.linkFarm "ast-grep-grammars" (
          lib.genAttrs' (lib.unique (map lib.last libraries)) (
            language: lib.nameValuePair "${language}.so" "${grammar language}/parser"
          )
        );
      in
      {
        packages = [ pkgs.ast-grep ];
      }
      // lib.optionalAttrs (libraries != [ ]) {
        variables.AST_GREP_TRUST_DIR = "$PRJ_ROOT/${lib.head (lib.head libraries)}";
        setup.ast-grep.run = ''
          mkdir -p -- "$AST_GREP_TRUST_DIR" && cd -- "$AST_GREP_TRUST_DIR"
          ln -sfn ${built} grammars
          ln -sf grammars/*.so .
          ${lib.getExe pkgs.jq} -cn --arg config "$PRJ_ROOT/sgconfig.yml" '[$config]' >trusted-configs.json
        '';
      };
  };

  # --- [CPP] ----------------------------------------------------------------------------

  cpp = {
    manifests = [
      "CMakeLists.txt"
      "CMakePresets.json"
    ];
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
        watch = lib.optional isDarwin "/var/db/xcode_select_link/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk/SDKSettings.plist";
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
              + lib.optionalString isDarwin ":$(/usr/bin/plutil -extract ProductBuildVersion raw \"$SDKROOT/System/Library/CoreServices/SystemVersion.plist\"):\${MACOSX_DEPLOYMENT_TARGET-}";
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
    defaults = _: {
      sdk = lib.defaultTo pkgs.local.dotnet-sdk (
        lib.mapNullable (
          version:
          pkgs.dotnetCorePackages."sdk_${lib.versions.major version}_${lib.versions.minor version}-bin"
        ) ((json "global.json").sdk.version or null)
      );
    };
    render = spec: {
      packages = [ spec.sdk ];
      variables = {
        DOTNET_ROOT = "${spec.sdk}/share/dotnet";
        DOTNET_CLI_TELEMETRY_OPTOUT = "1";
        DOTNET_NOLOGO = "1";
      }
      // lib.optionalAttrs isDarwin { MSBUILDDISABLENODEREUSE = "1"; };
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
      manifest = json "package.json";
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
    in
    {
      manifests = [ "package.json" ];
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
      render = spec: {
        packages = [ spec.package ] ++ lib.optional (spec.packageManager != null) spec.packageManager;
        path = lib.optional (exists "package.json") "$PRJ_ROOT/node_modules/.bin";
        setup = lib.optionalAttrs (spec.packageManager != null && locked) {
          pnpm.run = "pnpm install --frozen-lockfile && pnpm run --if-present prepare";
        };
      };
    };

  # --- [PYTHON] -------------------------------------------------------------------------

  python =
    let
      inherit (inputs.pyproject-nix.lib) pep440 pep508;
      interpreterFor =
        project:
        let
          pin = lib.optional (exists "${project}/.python-version") (
            lib.head (lib.splitString "\n" (lib.trim (text "${project}/.python-version")))
          );
          constraints = lib.concatMap pep440.parseVersionConds (
            lib.toList ((toml "${project}/pyproject.toml").project.requires-python or [ ])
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
      manifests = [ "pyproject.toml" ];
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
            // lib.optionalAttrs (sdk != null) { SDKROOT = "${sdk}"; }
            // lib.optionalAttrs (isDarwin && deploymentTarget != null) {
              MACOSX_DEPLOYMENT_TARGET = deploymentTarget;
            };
          build = native || spec.compiler != null || sdk != null || spec.variables != { };
          abi = builtins.substring 0 24 (
            builtins.hashString "sha256" (builtins.toJSON { inherit buildVariables; })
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
          environments = (toml "${spec.project}/pyproject.toml").tool.uv.environments or null;
          sync =
            spec.sync
            && (
              environments == null
              || lib.any (
                marker: pep508.evalMarkers (pep508.mkEnviron interpreter) (pep508.parseMarkers marker)
              ) environments
            );
          venv = relative "${spec.project}/.venv";
        in
        {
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
                  lib.unique (
                    map interpreterFor (lib.filter (project: exists "${project}/uv.lock") (projects "python"))
                  )
                )
              );
          variables = {
            UV_PYTHON_PREFERENCE = "only-system";
          }
          // lib.optionalAttrs build { UV_CACHE_DIR = "$XDG_CACHE_HOME/uv-abi/${abi}"; }
          // lib.optionalAttrs sync {
            VIRTUAL_ENV = "$([[ ! -d $PRJ_ROOT/${venv} ]] || printf %s \"$PRJ_ROOT/${venv}\")";
          }
          // lib.optionalAttrs (sync && spec.project != ".") { UV_PROJECT = "$PRJ_ROOT/${spec.project}"; };
          path = lib.optional sync "$PRJ_ROOT/${venv}/bin";
          watch = lib.optional sync venv;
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
    };

  # --- [RUST] ---------------------------------------------------------------------------

  rust = {
    manifests = [
      "Cargo.toml"
      "rust-toolchain.toml"
    ];
    defaults =
      spec:
      {
        project = ".";
        profile = "minimal";
        components = [ ];
        targets = [ ];
      }
      // (toml "${spec.project or "."}/rust-toolchain.toml").toolchain or {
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
              paths = lib.subtractLists (map (target: toString (dist._components.${target}.rustc-dev or "")) (
                lib.remove host selection.targets
              )) old.paths;
              buildCommand =
                old.buildCommand
                + lib.optionalString isLinux ''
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
        packages = [
          pkgs.rustup
          (lib.lowPrio toolchain)
        ]
        ++ lib.optional isLinux (lib.lowPrio pkgs.stdenv.cc);
        variables = {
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
        // lib.optionalAttrs (lib.any (component: component.pkg == "rust-src") installed) {
          RUST_SRC_PATH = "${toolchain}/lib/rustlib/src/rust/library";
        };
      };
  };

  # --- [SWIFT] --------------------------------------------------------------------------

  swift = {
    manifests = [ "Package.swift" ];
    defaults = _: { toolchain = pkgs.local.swift-toolchain; };
    render =
      spec:
      lib.optionalAttrs isDarwin {
        variables = {
          EXTERNAL_TOOLCHAINS_DIR = "${spec.toolchain}";
          TOOLCHAINS = "$(<${spec.toolchain}/bundle-id)";
        };
      };
  };
}
