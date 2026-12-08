{
  config,
  inputs,
  lib,
  mkDotnetTool,
  ...
}:
let
  inherit (config.local) manifest users;

  # --- [REPOSITORY] ---------------------------------------------------------------------

  repository = "Rasm";
  prefix = lib.toLower repository;
  inherit
    (lib.findFirst (row: row ? doppler) null (
      map (user: user.repositories.${repository} or { }) (lib.attrValues users)
    ))
    doppler
    ;
  # Rasm's mise lockfile_platforms, less windows-x64, which no Forge system builds
  systems = [
    "aarch64-darwin"
    "x86_64-linux"
  ];
  # Rasm's rust-toolchain.toml, restated since pure evaluation reads no file of its checkout
  rust = {
    channel = "nightly-2026-11-12";
    profile = "minimal";
    components = [
      "clippy"
      "rustfmt"
      "rust-analyzer"
      "rust-src"
      "rust-docs-json"
      "llvm-tools"
      "rustc-dev"
    ];
  };
  # Members of libs/python/blender/pyproject.toml's uv workspace that lie outside it, which mise resolves at cd
  blenderMembers = [
    "libs/python/blender"
    "products/apps/blender/*"
    "tests/libs/python/blender/*"
    "tests/products/apps/blender/*"
    "tests/support/blender"
  ];
  jars = lib.attrNames (lib.filterAttrs (_: row: row.jar or false) manifest.packages);

  # --- [TOOLS] --------------------------------------------------------------------------

  # Rasm's mise tool names, each the packages that replace it on one system; an empty list maps nothing
  tools =
    pkgs:
    let
      inherit (pkgs.stdenv.hostPlatform) isDarwin isLinux system;
      inherit (pkgs) local;
      llvm = pkgs.llvmPackages_23;
      macos = lib.optionals isDarwin;
      linux = lib.optionals isLinux;
      dotnetTool =
        name:
        mkDotnetTool {
          inherit pkgs;
          sdk = pkgs.dotnetCorePackages.sdk_11_0-bin;
        } name manifest.tools.dotnet.${name};
    in
    {

      # --- [SHELL]

      ast-grep = [ pkgs.ast-grep ];
      carapace = [ local.carapace ];
      fd = [ pkgs.fd ];
      "github:harehare/mq" = [ local.mq ];
      # Parser libraries come from the setup steps
      "http:tree-sitter-python" = [ ];
      "http:tree-sitter-rust" = [ ];
      "http:tree-sitter-swift" = [ ];
      jq = [ pkgs.jq ];
      ripgrep = [ pkgs.ripgrep ];
      sd = [ local.sd ];
      tree-sitter = [ local.tree-sitter ];
      yq = [ local.yq-go ];

      # --- [CHECKERS]

      "aqua:owenlamont/ryl" = [ local.ryl ];
      editorconfig-checker = [ pkgs.editorconfig-checker ];
      "github:BlankSpruce/gersemi" = [ pkgs.gersemi ];
      "github:Boshen/cargo-shear" = [ pkgs.cargo-shear ];
      "github:fonttools/fontspector" = lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [
        local.fontspector
      ];
      "github:pmd/pmd" = [ local.pmd ];
      "github:trailofbits/dylint" = [ local.cargo-dylint ];
      google-java-format = [ pkgs.google-java-format ];
      hk = [ local.hk ];
      jactionlint = [ local.jactionlint ];
      jscpd = [ local.jscpd ];
      pkl = [ local.pkl ];
      ruff = [ local.ruff ];
      shellcheck = [ local.shellcheck ];
      shfmt = [ local.shfmt ];
      swiftlint = macos [ pkgs.swiftlint ];
      tombi = [ local.tombi ];

      # --- [TOOLCHAINS]

      cargo-deny = [ local.cargo-deny ];
      cargo-insta = [ pkgs.cargo-insta ];
      cargo-nextest = [ local.cargo-nextest ];
      "cargo:cargo-edit" = [ pkgs.cargo-edit ];
      "cargo:cargo-mutants" = [ pkgs.cargo-mutants ];
      "cargo:icu4x-datagen" = [ local.icu4x-datagen ];
      cmake = [ local.cmake ];
      "conda:clang-format" = macos [ llvm.clang-tools ];
      "conda:clang-tools" = macos [ llvm.clang-tools ];
      "conda:clangxx" = macos [ llvm.clang ];
      "conda:pkgconf" = [ pkgs.pkgconf ];
      # Windows rows alone
      "conda:sqlite" = [ ];
      make = [ ];
      svg_to_ico = [ ];
      dotnet = [ pkgs.dotnetCorePackages.sdk_11_0-bin ];
      "dotnet:ClangSharpPInvokeGenerator" = [ (dotnetTool "ClangSharpPInvokeGenerator") ];
      "github:llvm/llvm-project" = linux [
        llvm.clang
        llvm.clang-tools
        llvm.lld
        llvm.llvm
      ];
      "github:microsoft/vcpkg-tool" = [ pkgs.vcpkg ];
      "http:emsdk" = [ pkgs.emscripten ];
      "http:rhino-sdk-cpp" = macos [ local.rhino-sdk-cpp ];
      # The source tree comes from a setup step
      "http:rustc-source" = [ ];
      java = [ pkgs.jdk27 ];
      ninja = [ pkgs.ninja ];
      node = [ pkgs.nodejs_27 ];
      pixi = [ local.pixi ];
      pnpm = [ local.pnpm ];
      uv = [ local.uv ];

      # --- [DIAGNOSTICS]

      "dotnet:dotnet-counters" = [ (dotnetTool "dotnet-counters") ];
      "dotnet:dotnet-dump" = [ (dotnetTool "dotnet-dump") ];
      "dotnet:dotnet-stack" = [ (dotnetTool "dotnet-stack") ];
      "dotnet:dotnet-trace" = [ (dotnetTool "dotnet-trace") ];
      "dotnet:ilspycmd" = [ (dotnetTool "ilspycmd") ];
      "github:microsoft/vscode-js-debug" = [ pkgs.vscode-js-debug ];
      "github:vadimcn/codelldb" = macos [ pkgs.vscode-extensions.vadimcn.vscode-lldb ];
      "github:viewizard/dncdbg" = [ local.dncdbg ];
      "http:lldb" = macos [ local.lldb ];

      # --- [CONTAINERS]

      colima = macos [ pkgs.colima ];
      "github:docker/buildx" = [ local.docker-buildx ];
      "github:docker/docker-credential-helpers" = macos [ pkgs.docker-credential-helpers ];
      "http:docker-cli" = [ local.docker-cli ];
      lima = macos [ pkgs.lima ];
      regctl = [ local.regctl ];

      # --- [SERVICES]

      "aqua:rclone/rclone" = [ local.rclone ];
      claude = [ inputs.llm-agents.packages.${system}.claude-code ];
      "conda:openssh" = linux [ pkgs.openssh ];
      "conda:zsh" = linux [ pkgs.zsh ];
      doppler = [ pkgs.doppler ];
      gh = [ local.gh ];
      git-lfs = [ pkgs.git-lfs ];
      "github:Link-/gh-token" = [ pkgs.gh-token ];
      "github:rudrankriyam/App-Store-Connect-CLI" = macos [ local.app-store-connect-cli ];
      "github:sparkle-project/Sparkle" = macos [ local.sparkle ];
      pulumi = [ local.pulumi ];

      # --- [AGENT_TOOLS]

      "npm:@modelcontextprotocol/conformance" = [ local.mcp-conformance ];

      # --- [HOST_UTILITIES]

      # Daily Blender builds publish mutable artifacts that no pin can hold
      "http:blender" = [ ];
      "http:blender-ext" = [ local.blender-ext ];
      "http:yak" = lib.filter (lib.meta.availableOn pkgs.stdenv.hostPlatform) [ local.yak ];

      # --- [MEDIA]

      "cargo:svg_to_ico" = [ local.svg_to_ico ];
      resvg = [ pkgs.resvg ];
      usvg = [ pkgs.resvg ];

      # --- [GHIDRA]

      "github:NationalSecurityAgency/ghidra" = [ pkgs.ghidra ];
    }
    // lib.mapAttrs' (jar: _: lib.nameValuePair "http:${jar}" [ local.${jar} ]) (
      lib.genAttrs jars lib.id
    );

  # --- [STEPS] --------------------------------------------------------------------------

  # Postinstall hooks of Rasm's tools, run by the setup of each row holding the tool
  toolSteps =
    { pkgs, root }:
    let
      parser = language: grammar: {
        run = ''
          extension=tools/ast-grep/grammars/${language}.js
          library=.cache/ast-grep/${language}.so
          build=.cache/ast-grep/build/${language}
          mkdir -p .cache/ast-grep
          if [ ! -f "$extension" ]; then
            ln -sf ${grammar}/parser "$library"
          elif [ ! -f "$library" ] || [ "$extension" -nt "$library" ] || [ "$(cat "$build/.source" 2>/dev/null)" != ${grammar.src} ]; then
            rm -rf "$build" "$library"
            mkdir -p "$build"
            cp -R ${grammar.src}/. "$build"
            chmod -R u+w "$build"
            (cd "$build" && tree-sitter generate -o src "${root}/$extension" && tree-sitter build -o "${root}/$library" .)
            printf %s ${grammar.src} >"$build/.source"
          fi
        '';
      };
      rustcSource = pkgs.fetchzip {
        url = "https://static.rust-lang.org/dist/${lib.removePrefix "nightly-" rust.channel}/rustc-nightly-src.tar.xz";
        hash = "sha256-P4db9KTClE9qzEHRV5+borbaWXr81ihQlvsf3P9JVsk=";
        postFetch = ''rm -rf "$out/src/llvm-project"'';
      };
    in
    {
      "github:docker/buildx".run = ''
        plugins="''${DOCKER_CONFIG:-$HOME/.docker}/cli-plugins"
        mkdir -p "$plugins"
        ln -sf ${lib.getExe pkgs.local.docker-buildx} "$plugins/"
      '';
      "http:rustc-source".run = ''
        mkdir -p .cargo
        ln -sfn ${rustcSource} .cargo/rustc-source
      '';
      "http:tree-sitter-python" = parser "python" pkgs.tree-sitter-grammars.tree-sitter-python;
      "http:tree-sitter-rust" = parser "rust" pkgs.tree-sitter-grammars.tree-sitter-rust;
      "http:tree-sitter-swift" = parser "swift" pkgs.tree-sitter-grammars.tree-sitter-swift;
      # Drops compile caches of other Node versions
      node.run = ''
        node -e "const { existsSync, readdirSync, rmSync } = require('node:fs'); const { join } = require('node:path'); const kept = 'v' + process.versions.node + '-' + process.arch + '-'; const walk = (dir, depth) => readdirSync(dir, { withFileTypes: true }).filter((entry) => entry.isDirectory()).forEach((entry) => /^v\d/.test(entry.name) ? entry.name.startsWith(kept) || rmSync(join(dir, entry.name), { recursive: true, force: true }) : depth < 2 && walk(join(dir, entry.name), depth + 1)); existsSync(process.env.NODE_COMPILE_CACHE) && walk(process.env.NODE_COMPILE_CACHE, 0)"
      '';
    };
  # Base postinstall hook: cargo clean once the build directory holds another rustc's output
  cargoClean.run = ''
    node -e "const { execSync } = require('node:child_process'); const { existsSync, readFileSync } = require('node:fs'); const read = (command) => execSync(command, { encoding: 'utf8' }); const built = JSON.parse(read('cargo metadata --format-version 1 --no-deps')).build_directory + '/.rustc_info.json'; existsSync(built) && !readFileSync(built, 'utf8').includes(read('rustc -vV').match(/commit-hash: (.+)/)[1]) && execSync('cargo clean', { stdio: 'inherit' })"
  '';
  # Rasm's [deps] in dependency order, nx-swift from the macOS overlay
  deps =
    pkgs:
    [
      {
        name = "pnpm";
        run = "pnpm install --frozen-lockfile";
      }
      {
        name = "uv";
        run = "pixi run --locked uv sync --locked --all-packages";
      }
      {
        name = "blender";
        dir = lib.head blenderMembers;
        run = "uv sync --locked --no-active --all-packages";
      }
      {
        name = "msbuild-analyzer";
        dir = "products/developer/nx/dotnet/analyzer";
        run = "dotnet publish --output dist";
      }
      {
        name = "ast-grep";
        run = ''
          node -e "const { mkdirSync, realpathSync, writeFileSync } = require('node:fs'); mkdirSync(process.env.AST_GREP_TRUST_DIR, { recursive: true }); writeFileSync(process.env.AST_GREP_TRUST_DIR + '/trusted-configs.json', JSON.stringify([realpathSync('sgconfig.yml')]))"
        '';
      }
      {
        name = "playwright";
        run = "playwright install chromium";
      }
      {
        name = "vcpkg";
        run = ''
          node -e "const { globSync, mkdirSync, readFileSync } = require('node:fs'); const { execFileSync } = require('node:child_process'); const { join } = require('node:path'); const root = join(process.env.CACHE_DIR, 'vcpkg', 'functions'); mkdirSync(process.env.X_VCPKG_REGISTRIES_CACHE, { recursive: true }); const ports = globSync('.config/cmake/ports/*/vcpkg.json').map((manifest) => JSON.parse(readFileSync(manifest, 'utf8'))).flatMap((port) => [port.dependencies, ...Object.values(port.features ?? {}).map((feature) => feature.dependencies)].flat()).filter((dependency) => dependency?.host).map((dependency) => dependency.name); execFileSync('vcpkg', ['x-set-installed', ...new Set(ports), '--x-install-root=' + join(root, 'installed'), '--x-buildtrees-root=' + join(root, 'buildtrees'), '--x-packages-root=' + join(root, 'packages')], { stdio: 'inherit' })"
        '';
      }
    ]
    ++ lib.optional pkgs.stdenv.hostPlatform.isDarwin {
      name = "nx-swift";
      dir = "products/developer/nx/swift/analyzer";
      run = ''
        swift build --configuration release --scratch-path dist --force-resolved-versions --disable-index-store
        node --input-type=module -e "import { workspaceRoot } from '@nx/devkit'; import { globWithWorkspaceContext, hashFile } from '@nx/devkit/internal'; import { writeFileSync } from 'node:fs'; import { join, relative } from 'node:path'; const sources = JSON.parse(process.argv[1]).map((glob) => join(relative(workspaceRoot, process.cwd()), glob)); writeFileSync('dist/out/Products/Release/nx-swift-analyzer.hash', JSON.stringify({ sources, files: Object.fromEntries((await globWithWorkspaceContext(workspaceRoot, sources)).map((file) => [file, hashFile(join(workspaceRoot, file))])) }))" ${
          lib.escapeShellArg (
            builtins.toJSON [
              "Package.swift"
              "Package.resolved"
              "Sources/**/*"
            ]
          )
        }
      '';
    }
    ++ [
      {
        # ci-derang's own dep: the interpreter the root requires-python names
        name = "python";
        run = ''uv python install --no-bin "$(yq -p toml -oy '.project."requires-python"' pyproject.toml)"'';
      }
    ];
  baseDeps = [
    "pnpm"
    "uv"
    "blender"
    "msbuild-analyzer"
    "ast-grep"
    "playwright"
    "vcpkg"
    "nx-swift"
  ];

  # --- [ROW_BUILDER] --------------------------------------------------------------------

  # One local.envs row from enabled mise tools, kept deps, and whether the base postinstall hook runs
  mkRasm =
    {
      enabled,
      kept ? baseDeps,
      hooks ? true,
      minimal ? false,
      blender ? false,
      extra ? { },
    }:
    let
      has = lib.flip lib.elem enabled;
      jarsOf = pkgs: map (jar: pkgs.local.${jar}) (lib.filter (jar: has "http:${jar}") jars);
    in
    {
      inherit repository systems;
      subpaths = lib.optionals blender blenderMembers;
      packages = pkgs: lib.concatMap (tool: (tools pkgs).${tool}) (lib.remove "rust" enabled);
      rust =
        if !has "rust" then
          null
        else if minimal then
          { inherit (rust) channel profile; }
        else
          rust;
      path =
        { pkgs, root }:
        let
          inherit (pkgs.stdenv.hostPlatform) isDarwin;
        in
        [
          "${root}/node_modules/.bin"
          "${root}/${lib.optionalString blender "${lib.head blenderMembers}/"}.venv/bin"
        ]
        ++ lib.optional isDarwin {
          command = ''printf '/Applications/Rhino %s.app/Contents/Resources/bin' "$(sed -n 's/.*<RhinoSdkVersion>\([0-9]*\)\..*/\1/p' ${root}/Directory.Build.props 2>/dev/null)"'';
        }
        ++ lib.optional (has "github:NationalSecurityAgency/ghidra") "${pkgs.ghidra}/lib/ghidra/support"
        ++
          lib.optional (has "github:vadimcn/codelldb" && isDarwin)
            "${pkgs.vscode-extensions.vadimcn.vscode-lldb}/share/vscode/extensions/vadimcn.vscode-lldb/adapter";
      variables =
        { pkgs, root }:
        let
          inherit (pkgs.stdenv.hostPlatform) isDarwin;
          cache = "${root}/.cache";
          artifacts = "${root}/.artifacts";
          venv = "${root}/${lib.optionalString blender "${lib.head blenderMembers}/"}.venv";
          colima = "${cache}/colima";
          cmakeTools = lib.concatMap (tool: lib.optionals (has tool) (tools pkgs).${tool}) [
            "cmake"
            "ninja"
            "conda:clangxx"
            "github:llvm/llvm-project"
            "github:microsoft/vcpkg-tool"
            "http:rhino-sdk-cpp"
          ];
          cmakeId = builtins.hashString "sha256" (toString cmakeTools);
        in
        {

          # --- [PYTHON]

          UV_PROJECT = if blender then "${root}/${lib.head blenderMembers}" else ".";
          VIRTUAL_ENV.command = "[ ! -d ${venv} ] || printf %s ${venv}";

          # --- [WORKSPACE_DIRECTORIES]

          ARTIFACTS_DIR = artifacts;
          CACHE_DIR = cache;
          PIXI_WORKSPACE_MANIFEST = "${root}/.config/pixi.toml";

          # --- [ARTIFACTS]

          DOTNET_DbgMiniDumpName = "${artifacts}/dotnet/%e-%p.dmp";
          FOUNDRY_OUTPUT_DIR = "${artifacts}/foundry";

          # --- [CACHES]

          AST_GREP_TRUST_DIR = "${cache}/ast-grep";
          CLOUDFLARE_DEV_REGISTRY_PATH = "${cache}/cloudflare/registry";
          FOUNDRY_CACHE_DIR = "${cache}/foundry";
          GHIDRA_JAVA_OPTIONS = "-Dapplication.cachedir=${cache}/ghidra/cache -Dapplication.tempdir=${cache}/ghidra/tmp";
          HK_CACHE_DIR = "${cache}/hk";
          HYPOTHESIS_STORAGE_DIRECTORY = "${cache}/hypothesis";
          NODE_COMPILE_CACHE = "${cache}/node";
          NX_WORKSPACE_DATA_DIRECTORY = "${cache}/nx/workspace-data";
          PLAYWRIGHT_BROWSERS_PATH = "${cache}/playwright/browsers";
          PLAYWRIGHT_TRANSFORM_CACHE_DIR = "${cache}/playwright/transform";
          RUFF_CACHE_DIR = "${cache}/ruff";
          RYL_SCHEMA_ALLOWED_ORIGINS = "https://www.schemastore.org";
          RYL_SCHEMA_CACHE_DIR = "${cache}/ryl/schemas";
          SE_CACHE_PATH = "${cache}/selenium";
          TOMBI_CACHE_HOME = "${cache}/tombi";
          UV_CACHE_DIR = "${cache}/uv";
          VCPKG_BINARY_SOURCES = "clear;files,${cache}/vcpkg/archives,readwrite";
          VCPKG_DOWNLOADS = "${cache}/vcpkg/downloads";
          X_VCPKG_REGISTRIES_CACHE = "${cache}/vcpkg/registries";

          # --- [CMAKE]

          CMAKE_SYSTEM_ENVIRONMENT_ACTION = "REFRESH";
          # The tool store paths, and on macOS the selected Xcode's version.plist
          CMAKE_SYSTEM_ENVIRONMENT_ID =
            if isDarwin then
              {
                command = ''{ plist="$(xcode-select -p 2>/dev/null)/../version.plist"; [ ! -f "$plist" ] || shasum -a 256 <"$plist"; printf %s ${cmakeId}; } | shasum -a 256 | cut -d " " -f 1'';
              }
            else
              cmakeId;

          # --- [SERVICES]

          DOPPLER_CONFIG = doppler.config;
          DOPPLER_PROJECT = doppler.project;

          # --- [OPTIONS]

          BUILDX_EXPERIMENTAL = "1";
          CF_QUIET = "1";
          CTX7_TELEMETRY_DISABLED = "1";
          DOTNET_CLI_TELEMETRY_OPTOUT = "1";
          DOTNET_NOLOGO = "1";
          MSBUILDDISABLENODEREUSE = "1";
          NX_DB_NAME = prefix;
          NX_ISOLATE_PLUGINS = "false";
          NX_PARALLEL = "100%";
          RUSTUP_AUTO_INSTALL = "0";
          RUSTUP_TOOLCHAIN = null;
          SHELLCHECK_OPTS = "--enable=all --external-sources --shell=bash";
          SWIFT_BACKTRACE = "enable=yes,interactive=no,warnings=suppressed";
          TEST_RUNNER_SWIFT_BACKTRACE = "enable=yes,interactive=no";
          UV_PYTHON_PREFERENCE = "only-managed";
          VCPKG_DISABLE_METRICS = "1";
          VCPKG_FORCE_SYSTEM_BINARIES = "1";
        }
        // lib.optionalAttrs (has "github:NationalSecurityAgency/ghidra") {
          GHIDRA_INSTALL_DIR = "${pkgs.ghidra}/lib/ghidra";
        }
        // lib.optionalAttrs (jarsOf pkgs != [ ]) {
          JAVAC_PLUGINS = lib.concatMapStringsSep ":" (jar: "${jar}/share/java/${jar.pname}.jar") (
            jarsOf pkgs
          );
        }
        // lib.optionalAttrs (has "github:microsoft/vcpkg-tool") {
          VCPKG_ROOT = "${pkgs.vcpkg}/share/vcpkg";
        }

        # --- [PLATFORM]

        // (
          if isDarwin then
            {
              COLIMA_HOME = colima;
              COLIMA_PROFILE = prefix;
              DOCKER_HOST = "unix://${colima}/${prefix}/docker.sock";
              TESTCONTAINERS_DOCKER_SOCKET_OVERRIDE = "/var/run/docker.sock";
              GHIDRA_PROJECT_DIR.command = ''printf %s "$HOME/Library/Caches/${prefix}/ghidra/projects"'';
              CLANG_NO_DEFAULT_CONFIG = "1";
              MACOSX_DEPLOYMENT_TARGET.command = ''sed -n 's/^MACOSX_DEPLOYMENT_TARGET *= *\([^ ]*\).*/\1/p' ${root}/.config/xcode.xcconfig 2>/dev/null'';
              SDKROOT.command = "xcrun --show-sdk-path 2>/dev/null || :";
              XCODE_XCCONFIG_FILE = "${root}/.config/xcode.xcconfig";
            }
            // lib.optionalAttrs (has "http:rhino-sdk-cpp") {
              RHINO_SDK_CPP_ROOT = "${pkgs.local.rhino-sdk-cpp}";
            }
          else
            {
              GHIDRA_PROJECT_DIR.command = ''printf %s "/var/tmp/''${HOME##*/}/${prefix}/ghidra/projects"'';
            }
        )
        // extra;
      # Blender rows share the worktree, whose setup the rasm row runs
      setup =
        { pkgs, root }:
        let
          steps = toolSteps { inherit pkgs root; };
        in
        lib.optionals (!blender) (
          lib.concatMap (tool: lib.optional (steps ? ${tool}) steps.${tool}) enabled
          ++ lib.optional (hooks && has "rust") cargoClean
          ++ map (dep: removeAttrs dep [ "name" ]) (lib.filter (dep: lib.elem dep.name kept) (deps pkgs))
        );
    };

  # --- [ROWS] ---------------------------------------------------------------------------

  # The interactive env: every [tools] row but the CI-only ones, whose names evaluate no package, and rust, which no catalog row holds
  base =
    lib.subtractLists [
      "claude"
      "conda:zsh"
      "http:lldb"
    ] (lib.attrNames (tools null))
    ++ [ "rust" ];
  # Each mise.ci-<row>.toml: [settings] enable_tools, [deps] disable, [hooks] override, and [env]
  ciRows = {
    actions = {
      enabled = [
        "jactionlint"
        "shellcheck"
      ];
      kept = [ ];
      hooks = false;
      extra.RUSTUP_TOOLCHAIN = "stable";
    };
    apple = {
      enabled = [
        "cargo:icu4x-datagen"
        "gh"
        "hk"
        "http:emsdk"
        "jq"
        "node"
        "pnpm"
        "rust"
        "swiftlint"
        "uv"
        "yq"
      ];
      kept = [
        "pnpm"
        "nx-swift"
      ];
      hooks = false;
      minimal = true;
    };
    blender = {
      enabled = [
        "http:blender"
        "http:blender-ext"
        "jq"
        "node"
        "pnpm"
        "rust"
        "uv"
      ];
      kept = [
        "pnpm"
        "blender"
      ];
      hooks = false;
      minimal = true;
    };
    browser = {
      enabled = [
        "gh"
        "jq"
        "node"
        "pnpm"
        "rust"
        "uv"
      ];
      kept = [
        "pnpm"
        "playwright"
      ];
      hooks = false;
      minimal = true;
    };
    cpp = {
      enabled = [
        "cmake"
        "conda:clang-format"
        "conda:clang-tools"
        "conda:clangxx"
        "conda:pkgconf"
        "github:BlankSpruce/gersemi"
        "github:llvm/llvm-project"
        "github:microsoft/vcpkg-tool"
        "hk"
        "http:rhino-sdk-cpp"
        "jq"
        "ninja"
        "node"
        "pnpm"
        "rust"
        "uv"
      ];
      kept = [
        "pnpm"
        "vcpkg"
      ];
      hooks = false;
      minimal = true;
    };
    deploy = {
      enabled = [
        "conda:openssh"
        "doppler"
        "github:docker/buildx"
        "http:docker-cli"
        "jq"
        "node"
        "pnpm"
        "pulumi"
        "rust"
        "uv"
      ];
      kept = [ "pnpm" ];
      hooks = false;
      minimal = true;
    };
    derang = {
      enabled = [
        "cargo-nextest"
        "dotnet"
        "github:microsoft/vscode-js-debug"
        "github:trailofbits/dylint"
        "github:vadimcn/codelldb"
        "github:viewizard/dncdbg"
        "http:lldb"
        "jq"
        "node"
        "pnpm"
        "rust"
        "uv"
        "yq"
      ];
      kept = [
        "pnpm"
        "msbuild-analyzer"
        "python"
      ];
    };
    dotnet = {
      enabled = [
        "cmake"
        "conda:sqlite"
        "dotnet"
        "dotnet:ClangSharpPInvokeGenerator"
        "dotnet:dotnet-dump"
        "github:llvm/llvm-project"
        "hk"
        "http:yak"
        "jq"
        "node"
        "pnpm"
        "resvg"
        "ripgrep"
        "rust"
        "svg_to_ico"
        "usvg"
        "uv"
        "yq"
      ];
      kept = [
        "pnpm"
        "msbuild-analyzer"
      ];
      hooks = false;
      minimal = true;
    };
    dotnet-macos = {
      enabled = [
        "cargo:svg_to_ico"
        "cmake"
        "conda:clang-tools"
        "conda:clangxx"
        "dotnet"
        "dotnet:ClangSharpPInvokeGenerator"
        "dotnet:dotnet-dump"
        "github:microsoft/vcpkg-tool"
        "http:rhino-sdk-cpp"
        "http:yak"
        "jq"
        "ninja"
        "node"
        "pnpm"
        "resvg"
        "rust"
        "usvg"
        "uv"
        "yq"
      ];
      kept = [
        "pnpm"
        "msbuild-analyzer"
        "vcpkg"
      ];
      hooks = false;
      minimal = true;
    };
    java = {
      enabled = [
        "fd"
        "github:NationalSecurityAgency/ghidra"
        "github:pmd/pmd"
        "google-java-format"
        "hk"
        "java"
      ]
      ++ map (jar: "http:${jar}") jars;
      kept = [ ];
      hooks = false;
      extra.RUSTUP_TOOLCHAIN = "stable";
    };
    lint = {
      enabled = [
        "aqua:owenlamont/ryl"
        "ast-grep"
        "editorconfig-checker"
        "hk"
        "http:tree-sitter-python"
        "http:tree-sitter-rust"
        "http:tree-sitter-swift"
        "jactionlint"
        "node"
        "pkl"
        "pnpm"
        "shellcheck"
        "shfmt"
        "tombi"
        "tree-sitter"
      ];
      kept = [
        "pnpm"
        "ast-grep"
      ];
      hooks = false;
      extra.RUSTUP_TOOLCHAIN = "stable";
    };
    python = {
      enabled = [
        "github:fonttools/fontspector"
        "hk"
        "http:blender-ext"
        "jq"
        "node"
        "pixi"
        "pnpm"
        "ripgrep"
        "ruff"
        "rust"
        "uv"
      ];
      kept = [
        "pnpm"
        "uv"
      ];
      hooks = false;
      minimal = true;
    };
    release = {
      enabled = [
        "aqua:rclone/rclone"
        "cargo:svg_to_ico"
        "cmake"
        "conda:clang-tools"
        "conda:clangxx"
        "conda:pkgconf"
        "dotnet"
        "dotnet:ClangSharpPInvokeGenerator"
        "gh"
        "github:microsoft/vcpkg-tool"
        "github:sparkle-project/Sparkle"
        "http:blender-ext"
        "http:rhino-sdk-cpp"
        "http:yak"
        "jq"
        "ninja"
        "node"
        "pnpm"
        "resvg"
        "rust"
        "usvg"
        "uv"
        "yq"
      ];
      kept = [
        "pnpm"
        "msbuild-analyzer"
        "vcpkg"
        "nx-swift"
      ];
    };
    rust = {
      enabled = [
        "cargo-deny"
        "cargo-nextest"
        "conda:pkgconf"
        "conda:sqlite"
        "github:Boshen/cargo-shear"
        "github:trailofbits/dylint"
        "hk"
        "jq"
        "node"
        "npm:@modelcontextprotocol/conformance"
        "pnpm"
        "rust"
        "uv"
      ];
      kept = [ "pnpm" ];
    };
    ts = {
      enabled = [
        "cargo:icu4x-datagen"
        "carapace"
        "claude"
        "conda:openssh"
        "conda:zsh"
        "gh"
        "github:docker/buildx"
        "github:harehare/mq"
        "http:docker-cli"
        "http:emsdk"
        "jq"
        "jscpd"
        "node"
        "pnpm"
        "pulumi"
        "rust"
        "sd"
        "uv"
        "yq"
      ];
      kept = [ "pnpm" ];
      hooks = false;
      minimal = true;
    };
    unreal = {
      enabled = [
        "cmake"
        "gh"
        "jq"
        "ninja"
        "node"
        "pnpm"
        "rust"
        "uv"
      ];
      kept = [ "pnpm" ];
    };
  };
in
{

  # --- [DEFINITIONS] --------------------------------------------------------------------

  # mise stays authoritative in Rasm until these rows activate
  config.local.envs = {
    ${prefix} = mkRasm { enabled = base; };
    "${prefix}-blender" = mkRasm {
      enabled = base;
      blender = true;
    };
  }
  // lib.mapAttrs' (row: spec: lib.nameValuePair "${prefix}-ci-${row}" (mkRasm spec)) ciRows;
}
