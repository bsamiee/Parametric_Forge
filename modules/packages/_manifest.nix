{ lib, systems }:
let
  pins = lib.importJSON ./pins.json;

  # --- [TARGETS] ------------------------------------------------------------------------

  platforms = lib.genAttrs systems lib.systems.elaborate;
  targets = rec {
    windows = {
      aarch64-windows = "arm64";
      x86_64-windows = "x64";
    };
    windowsGo = windows // {
      x86_64-windows = "amd64";
    };
    windowsCpu = lib.mapAttrs (system: _: lib.removeSuffix "-windows" system) windows;
    rustGnu = lib.mapAttrs (_: platform: platform.rust.cargoShortTarget) platforms;
    rust = lib.mapAttrs (_: lib.replaceStrings [ "-gnu" ] [ "-musl" ]) rustGnu;
    go = lib.mapAttrs (_: { go, ... }: "${go.GOOS}_${go.GOARCH}") platforms;
    goDash = lib.mapAttrs (_: lib.replaceStrings [ "_" ] [ "-" ]) go;
    osx = goDash // {
      aarch64-darwin = "osx-arm64";
    };
    node = lib.mapAttrs (_: { node, ... }: "${node.platform}-${node.arch}") platforms;
    dotnet = node // {
      inherit (osx) aarch64-darwin;
    };
  };

  # --- [BLENDER_DAILIES] ----------------------------------------------------------------

  blenderDaily = {
    kind = "blender-daily";
    feeds = map (path: "https://builder.blender.org/download/daily/${path}?format=json&v=1") [
      ""
      "archive/"
    ];
    platforms = {
      x86_64-linux = "linux";
      aarch64-darwin = "darwin";
    };
    builds = {
      linux = [
        "x86_64"
        "xz"
      ];
      darwin = [
        "arm64"
        "dmg"
      ];
    };
    checkout = {
      domain = "projects.blender.org";
      owner = "blender";
      repo = "blender";
      sparseCheckout = [
        "doc/python_api"
        "release/license/spdx"
        "scripts/addons_core/bl_pkg/cli"
        "scripts/templates_py"
        "source/blender/bmesh/intern"
      ];
      fetchLFS = true;
    };
    followPointer = true;
  };

  # --- [POWERSHELL_MODULES] -------------------------------------------------------------

  psModules = [
    "ExchangeOnlineManagement"
    "MicrosoftTeams"
    "Pester"
    "PnP.PowerShell"
    "PSScriptAnalyzer"
  ];

  # --- [MAVEN_JARS] ---------------------------------------------------------------------

  mavenBase = "https://maven-central.storage-download.googleapis.com/maven2";
  mavenJar =
    {
      path,
      artifact ? "${baseNameOf path}-{ver}.jar",
      homepage,
      description,
    }:
    {
      jar = true;
      mainProgram = null;
      hydraPlatforms = [ ];
      sourceProvenance = [ "binaryBytecode" ];
      inherit homepage description;
      source = {
        kind = "xml";
        url = "${mavenBase}/${path}/maven-metadata.xml";
        xpath = "versioning/release";
        assetUrl = "${mavenBase}/${path}/{ver}/${artifact}";
      };
    };
  mavenJars = {
    checker-qual = mavenJar {
      path = "org/checkerframework/checker-qual";
      homepage = "https://checkerframework.org/";
      description = "Checker Framework type qualifier annotations";
    };
    dataflow-errorprone = mavenJar {
      path = "io/github/eisop/dataflow-errorprone";
      homepage = "https://github.com/eisop/checker-framework";
      description = "EISOP Checker Framework dataflow analysis for Error Prone";
    };
    dataflow-nullaway = mavenJar {
      path = "org/checkerframework/dataflow-nullaway";
      homepage = "https://checkerframework.org/";
      description = "Checker Framework dataflow analysis for NullAway";
    };
    error-prone = mavenJar {
      path = "com/google/errorprone/error_prone_core";
      artifact = "error_prone_core-{ver}-with-dependencies.jar";
      homepage = "https://errorprone.info/";
      description = "Google Error Prone javac static analysis plugin";
    };
    jspecify = mavenJar {
      path = "org/jspecify/jspecify";
      homepage = "https://jspecify.dev/";
      description = "JSpecify standard Java nullness annotations";
    };
    nullaway = mavenJar {
      path = "com/uber/nullaway/nullaway";
      homepage = "https://github.com/uber/NullAway";
      description = "Uber NullAway nullness checker plugin for Error Prone";
    };
  };

  # --- [ASTRAL] -------------------------------------------------------------------------

  astral =
    lib.mapAttrs
      (
        name:
        {
          description,
          commands ? [ name ],
        }:
        {
          inherit description;
          bin = lib.genAttrs commands (bin: "${name}-*/${bin}");
          completion = "generate-shell-completion {shell}";
          source = {
            repo = "astral-sh/${name}";
            tagPrefix = "";
            asset = "${name}-{plat}.tar.gz";
            platforms = targets.rustGnu;
          };
        }
      )
      {
        ruff.description = "Python linter and formatter";
        ty.description = "Python type checker and language server";
        uv = {
          description = "Python package and project manager";
          commands = [
            "uv"
            "uvx"
          ];
        };
      };

  # --- [PNPM] ---------------------------------------------------------------------------

  pnpm = {
    bundle = { };
    description = "Fast, disk space efficient package manager";
    homepage = "https://pnpm.io";
    source = {
      repo = "pnpm/pnpm";
      semverSort = true;
      unpack = true;
      stripRoot = false;
      asset = "pnpm-{plat}.tar.gz";
      platforms = targets.node;
    };
  };

  # --- [RHINO] --------------------------------------------------------------------------

  rhinoDaily = {
    kind = "xml";
    url = "https://files.mcneel.com/rhino/9/mac/updates/commercialBleedingEdgeUpdates.xml";
    xpath = "channel/item/enclosure";
    attribute = "{http://www.andymatuschak.org/xml-namespaces/sparkle}version";
    cadence = "nightly";
    assetUrl = "https://files.mcneel.com/dujour/dmg/rhino_{ver}.dmg";
  };

  rhinoSdk =
    path: platforms:
    {
      kind = "rhino-sdk";
      inherit (rhinoDaily)
        url
        cadence
        xpath
        attribute
        ;
      index = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=dujour/exe/${path}";
      download = "https://files.mcneel.com/";
    }
    // lib.optionalAttrs (platforms != null) { inherit platforms; };

  rhinoRepository = {
    kind = "apt";
    url = "https://mcneel-packages.s3.amazonaws.com/deb";
    suite = "stable";
    component = "main";
    platforms = {
      aarch64-linux = "arm64";
      x86_64-linux = "amd64";
    };
  };

  rhinoProject = {
    kind = "git";
    url = "https://github.com/mcneel/rhino_sdk_cpp.git";
    ref = "refs/tags/v*";
    tagPrefix = "v";
    versionRegex = "[0-9]+(?:\\.[0-9]+){3}";
    semverSort = true;
    unpack = true;
    assetUrl = "https://github.com/mcneel/rhino_sdk_cpp/archive/refs/tags/v{ver}.tar.gz";
  };

  # --- [SWIFT_SNAPSHOT] -----------------------------------------------------------------

  swiftBranch = "6.5.x";
  swiftSnapshot = {
    kind = "json";
    cadence = "nightly";
    url = "https://www.swift.org/api/v1/install/dev/${swiftBranch}/macos.json";
    items = [ "universal" ];
    version = [ "dir" ];
    prefix = "swift-";
    versionRegex = "${lib.escapeRegex swiftBranch}-DEVELOPMENT-SNAPSHOT-[0-9-]+-[a-z]";
  };
  swiftHostSources = swiftSnapshot // {
    pairedWith = "swift-toolchain";
    assetUrl = "https://raw.githubusercontent.com/swiftlang/swift/swift-{ver}/{plat}";
    platforms = {
      "ObservationMacros/Availability.swift" = "lib/Macros/Sources/ObservationMacros/Availability.swift";
      "ObservationMacros/Extensions.swift" = "lib/Macros/Sources/ObservationMacros/Extensions.swift";
      "ObservationMacros/ObservableMacro.swift" =
        "lib/Macros/Sources/ObservationMacros/ObservableMacro.swift";
      "SwiftInProcPluginServer/InProcPluginServer.swift" =
        "tools/swift-plugin-server/Sources/SwiftInProcPluginServer/InProcPluginServer.swift";
    };
  };

  # --- [RELEASES] -----------------------------------------------------------------------

  packageDefs =
    astral
    // mavenJars
    // {
      app-store-connect = {
        raw = true;
        mainProgram = "asc";
        description = "App Store Connect CLI for managing releases, TestFlight, metadata, and signing";
        source = {
          repo = "rudrankriyam/App-Store-Connect-CLI";
          tagPrefix = "";
          asset = "asc_{ver}_{plat}";
          platforms.aarch64-darwin = "macOS_arm64";
        };
      };
      arbitre = {
        completion = "--completion={shell}";
        man = [ "man/arbitre.1" ];
        description = "Static checker for GitHub Actions workflow files";
        homepage = "https://arbitre.jdx.dev";
        source = {
          repo = "jdx/arbitre";
          asset = "arbitre_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      awscli2 = {
        mainProgram = "aws";
        description = "AWS Command Line Interface v2, the official bundled installer build";
        homepage = "https://aws.amazon.com/cli/";
        source = {
          kind = "git";
          url = "https://github.com/aws/aws-cli.git";
          ref = "refs/tags/2.*";
          tagPrefix = "";
          versionRegex = "2\\.[0-9]+\\.[0-9]+";
          semverSort = true;
          verifyAssets = true;
          assetUrl = "https://awscli.amazonaws.com/AWSCLIV2-{ver}.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      bambu = {
        description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
        source = {
          repo = "voska/bambu";
          asset = "bambu_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      blender-daily = {
        bundle = { };
        assets = { inherit (pins.blender-daily.assets) x86_64-linux; };
        mainProgram = "blender";
        description = "Blender daily alpha release for headless Linux CI";
        homepage = "https://builder.blender.org/";
        mirrors =
          url:
          lib.unique [
            url
            "${lib.removeSuffix "/archive" (dirOf url)}/archive/${baseNameOf url}"
          ];
        source = blenderDaily;
      };
      boat = {
        raw = true;
        completion = "completions {shell}";
        description = "Boat sandbox CLI";
        homepage = "https://boat.dev/";
        source = {
          kind = "git";
          cadence = "nightly";
          url = "https://github.com/ariana-dot-dev/agent-server.git";
          ref = "refs/tags/boat-cli-v*";
          tagPrefix = "boat-cli-v";
          versionRegex = "[0-9]+\\.[0-9]+\\.[0-9]+";
          semverSort = true;
          verifyAssets = true;
          assetUrl = "https://github.com/ariana-dot-dev/agent-server/releases/download/boat-cli-v{ver}/boat-{plat}";
          platforms = targets.node // lib.mapAttrs (_: _: "windows-x64.exe") targets.windows;
        };
      };
      bottom = {
        version = "0-nightly-${pins.bottom.version}";
        mainProgram = "btm";
        description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
        source = {
          repo = "ClementTsang/bottom";
          tagPrefix = "nightly-";
          followPointer = true;
          asset = "bottom_{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      cargo-dylint = {
        description = "Tool for running Rust lints from dynamic libraries";
        source = {
          repo = "trailofbits/dylint";
          unpack = true;
          asset = "cargo-dylint-{plat}-v{ver}.tar.gz";
          platforms = targets.rustGnu;
        };
      };
      cargo-nextest = {
        description = "Next-generation test runner for Rust";
        homepage = "https://nexte.st/";
        source = {
          repo = "nextest-rs/nextest";
          tagPrefix = "cargo-nextest-";
          asset = "cargo-nextest-{ver}-{plat}.tar.gz";
          platforms = targets.rust // {
            aarch64-darwin = "universal-apple-darwin";
          };
        };
      };
      chrome-devtools-mcp = {
        mainProgram = "chrome-devtools";
        description = "MCP server and CLI for Chrome DevTools";
        homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
        source = {
          kind = "json";
          url = "https://registry.npmjs.org/chrome-devtools-mcp/latest";
          version = [ "version" ];
          asset = {
            path = [ "dist" ];
            url = "tarball";
            digest = "integrity";
          };
        };
      };
      codelldb = {
        description = "Native LLDB debug adapter for VS Code and DAP clients";
        source = {
          repo = "vadimcn/codelldb";
          asset = "codelldb-{plat}.vsix";
          platforms = targets.node;
        };
      };
      curl-impersonate = {
        mainProgram = null;
        description = "curl build that sends browser TLS and HTTP/2 fingerprints";
        source = {
          repo = "lexiforest/curl-impersonate";
          unpack = true;
          stripRoot = false;
          asset = "curl-impersonate-v{ver}.{plat}.tar.gz";
          platforms = {
            aarch64-darwin = "arm64-macos";
            aarch64-windows = "arm64-win32";
            x86_64-windows = "x86_64-win32";
            x86_64-linux = "x86_64-linux-musl";
            aarch64-linux = "aarch64-linux-musl";
          };
        };
      };
      diffenator3 = {
        bin = lib.genAttrs [ "diffenator3" "diff3proof" ] lib.id;
        description = "Font version comparison over tables, kerning, glyphs, and rendered words";
        source = {
          repo = "googlefonts/diffenator3";
          unpack = true;
          asset = "diffenator3-{ver}-{plat}.tar.gz";
          platforms = removeAttrs targets.rustGnu [ "aarch64-linux" ];
        };
      };
      dncdbg = {
        description = "Managed .NET debugger with Debug Adapter Protocol support";
        source = {
          repo = "viewizard/dncdbg";
          asset = "dncdbg-{ver}-{plat}";
          platforms = {
            aarch64-darwin = "macos-arm64.zip";
            x86_64-linux = "linux-x64.tar.gz";
            aarch64-linux = "linux-arm64.tar.gz";
          };
        };
      };
      docker-buildx = {
        raw = true;
        description = "Docker CLI plugin for extended build capabilities with BuildKit";
        source = {
          repo = "docker/buildx";
          asset = "buildx-v{ver}.{plat}";
          platforms = targets.goDash;
        };
      };
      doctl = {
        completion = "completion {shell}";
        description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
        source = {
          repo = "digitalocean/doctl";
          asset = "doctl-{ver}-{plat}.tar.gz";
          platforms = targets.goDash;
        };
      };
      duckdb = {
        description = "In-process analytical SQL database CLI";
        homepage = "https://duckdb.org/";
        source = {
          kind = "duckdb";
          repo = "duckdb/duckdb";
          asset = "duckdb-cli-{plat}.tar.gz";
          extensionUrl = "https://extensions.duckdb.org/v{ver}/{plat}/{extension}.duckdb_extension.gz";
          extensions = [
            "spatial"
            "excel"
            "httpfs"
            "sqlite_scanner"
          ];
          cliPlatforms = targets.osx;
          extPlatforms = lib.mapAttrs (_: lib.replaceStrings [ "-" ] [ "_" ]) targets.osx;
        };
      };
      energyplus = {
        bundle = {
          exclude = [
            "ExampleFiles"
            "Documentation"
          ];
          env = [ "ENERGYPLUS_DIR" ];
        };
        bin =
          lib.genAttrs [
            "energyplus"
            "runenergyplus"
            "runepmacro"
            "runreadvars"
            "EPMacro"
            "ExpandObjects"
            "ConvertInputFormat"
          ] lib.id
          // {
            "energyplus-${pins.energyplus.version}" = "energyplus";
            "ConvertInputFormat-${pins.energyplus.version}" = "ConvertInputFormat";
          };
        description = "Whole building energy simulation runtime";
        homepage = "https://energyplus.net";
        source = {
          repo = "NatLabRockies/EnergyPlus";
          tagRegex = "^v[0-9.]+(-RC[0-9]+)?$";
          unpack = true;
          platforms = {
            aarch64-darwin = "-Darwin-.*-arm64\\.tar\\.gz$";
            x86_64-linux = "-Linux-Ubuntu.*-x86_64\\.tar\\.gz$";
            aarch64-linux = "-Linux-Ubuntu.*-arm64\\.tar\\.gz$";
          };
        };
      };
      extendscript-debug = {
        mainProgram = null;
        sourceProvenance = [ "binaryBytecode" ];
        description = "Adobe ExtendScript Debugger VS Code extension bundle";
        homepage = "https://marketplace.visualstudio.com/items?itemName=adobe.extendscript-debug";
        source = {
          kind = "vs-marketplace";
          extension = "adobe.extendscript-debug";
        };
      };
      fontc = {
        description = "Font compiler from UFO, Glyphs, and designspace sources";
        source = {
          repo = "googlefonts/fontc";
          tagPrefix = "fontc-v";
          asset = "fontc-{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      fontspector = {
        description = "Rust font quality assurance checker";
        source = {
          repo = "fonttools/fontspector";
          tagPrefix = "fontspector-v";
          unpack = true;
          asset = "fontspector-{ver}-{plat}.tar.gz";
          platforms = removeAttrs targets.rustGnu [ "aarch64-linux" ];
        };
      };
      gam = {
        bundle = { };
        description = "Google Workspace administration command-line client";
        source = {
          repo = "GAM-team/GAM";
          bundles = {
            aarch64-windows = "gam-{ver}-windows-arm64.zip";
            x86_64-windows = "gam-{ver}-windows-x86_64.zip";
          };
          unpack = true;
          platforms = {
            aarch64-darwin = "-macos([0-9.]+)-arm64\\.tar\\.xz$";
            x86_64-linux = "-linux-x86_64-glibc([0-9.]+)\\.tar\\.xz$";
            aarch64-linux = "-linux-arm64-glibc([0-9.]+)\\.tar\\.xz$";
          };
        };
      };
      gemini-api = {
        completion = "completion {shell}";
        description = "Gemini Interactions API command-line client for generation, media analysis, files, and managed agents";
        source = {
          repo = "google-gemini/gemini-api-cli";
          asset = "gemini-api_{plat}.tar.gz";
          bundles = {
            aarch64-windows = "gemini-api_Windows_arm64.zip";
            x86_64-windows = "gemini-api_Windows_x86_64.zip";
          };
          platforms = {
            aarch64-darwin = "Darwin_arm64";
            x86_64-linux = "Linux_x86_64";
            aarch64-linux = "Linux_arm64";
          };
        };
      };
      higgsfield = {
        bin.higgsfield = "hf";
        completion = "completion {shell}";
        description = "Generate images, videos and marketing assets on a Higgsfield plan";
        source = {
          repo = "higgsfield-ai/cli";
          asset = "hf_{ver}_{plat}.tar.gz";
          platforms = targets.go // lib.mapAttrs (_: arch: "windows_${arch}") targets.windowsGo;
        };
      };
      hk = {
        completion = "completion {shell}";
        description = "Git hook and project lint manager";
        homepage = "https://hk.jdx.dev/";
        source = {
          repo = "jdx/hk";
          asset = "hk-{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      hostinger = {
        completion = "completion {shell}";
        man = [ "manpages/*.1" ];
        description = "Hostinger API command-line client for VPS, DNS, domains, mail, and hosting";
        source = {
          repo = "hostinger/api-cli";
          asset = "hostinger-{ver}-{plat}.tar.gz";
          platforms = targets.goDash // lib.mapAttrs (_: arch: "windows-${arch}") targets.windowsGo;
        };
      };
      ifcconvert = {
        bundle = { };
        mainProgram = "IfcConvert";
        description = "IFC geometry to glTF, OBJ, SVG, and STEP";
        homepage = "https://ifcopenshell.org";
        source = {
          repo = "IfcOpenShell/IfcOpenShell";
          tagPrefix = "ifcconvert-";
          unpack = true;
          stripRoot = false;
          asset = "ifcconvert-{ver}-{plat}.zip";
          platforms = {
            aarch64-darwin = "macosm164";
            x86_64-linux = "linux64";
            aarch64-linux = "linuxarm64";
          };
        };
      };
      jscpd = {
        description = "Copy/paste detector for source code";
        source = {
          repo = "kucherenko/jscpd";
          asset = "jscpd-{plat}.tar.gz";
          platforms = {
            aarch64-darwin = "darwin-arm64";
            x86_64-linux = "linux-x64-gnu";
            aarch64-linux = "linux-arm64-gnu";
          };
        };
      };
      llvm-mingw = {
        mainProgram = null;
        description = "LLVM-based MinGW-w64 cross-compilation toolchain with UCRT";
        source = {
          repo = "mstorsjo/llvm-mingw";
          tagPrefix = "";
          tagRegex = "^[0-9]{8}$";
          asset = "llvm-mingw-{ver}-ucrt-{plat}.tar.xz";
          platforms.x86_64-linux = "ubuntu-22.04-x86_64";
          bundles = lib.mapAttrs (_: cpu: "llvm-mingw-{ver}-ucrt-${cpu}.zip") targets.windowsCpu;
        };
      };
      macmon = {
        description = "Apple Silicon CPU, GPU, ANE, power, disk, network, and battery monitor without sudo";
        source = {
          repo = "vladkens/macmon";
          unpack = true;
          stripRoot = false;
          asset = "macmon-v{ver}-{plat}.tar.gz";
          platforms = { inherit (targets.rust) aarch64-darwin; };
        };
      };
      mq = {
        raw = true;
        completion = "completion {shell}";
        description = "jq-style queries and edits over Markdown structure";
        homepage = "https://mqlang.org/";
        source = {
          repo = "harehare/mq";
          asset = "mq-{plat}";
          platforms = targets.rust // lib.mapAttrs (_: cpu: "${cpu}-pc-windows-msvc.exe") targets.windowsCpu;
        };
      };
      nodejs-standalone = {
        mainProgram = "node";
        bin.node = "bin/node";
        description = "Node.js release build linking system libraries alone, which single executable applications embed";
        homepage = "https://nodejs.org/";
        source = {
          kind = "json";
          url = "https://nodejs.org/dist/index.json";
          version = [ "version" ];
          prefix = "v";
          semverSort = true;
          verifyAssets = true;
          unpack = true;
          assetUrl = "https://nodejs.org/dist/v{ver}/node-v{ver}-{plat}.tar.xz";
          platforms = { inherit (targets.node) aarch64-darwin; };
        };
      };
      openstudio = {
        bundle.exclude = [
          "Examples"
          "include"
        ];
        bin = {
          openstudio = "bin/openstudio";
          openstudio-install-utility = "bin/install_utility";
        };
        description = "OpenStudio SDK and CLI for whole-building energy modeling";
        homepage = "https://openstudio.net";
        source = {
          repo = "NatLabRockies/OpenStudio";
          unpack = true;
          platforms.aarch64-darwin = "-Darwin-arm64\\.tar\\.gz$";
        };
      };
      opentelemetry-collector-contrib = {
        mainProgram = "otelcol-contrib";
        description = "OpenTelemetry Collector Contrib distribution";
        homepage = "https://opentelemetry.io/docs/collector/";
        source = {
          repo = "open-telemetry/opentelemetry-collector-releases";
          tagRegex = "^v[0-9]+\\.[0-9]+\\.[0-9]+$";
          asset = "otelcol-contrib_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      pandoc = {
        description = "Universal document converter";
        homepage = "https://pandoc.org/";
        source = {
          repo = "jgm/pandoc";
          tagPrefix = "";
          unpack = true;
          asset = "pandoc-{ver}-{plat}";
          platforms = {
            aarch64-darwin = "arm64-macOS.zip";
            x86_64-linux = "linux-amd64.tar.gz";
            aarch64-linux = "linux-arm64.tar.gz";
          }
          // lib.mapAttrs (_: _: "windows-x86_64.zip") targets.windows;
        };
      };
      pdfm-mcp = {
        description = "Parallels Desktop MCP server for VM power, guest exec, input, screen capture, snapshots, and settings";
        source = {
          repo = "Parallels/pdfm-mcp";
          asset = "pdfm-mcp_{ver}_{plat}.tar.gz";
          platforms.aarch64-darwin = "darwin_universal";
        };
      };
      pkl = {
        raw = true;
        description = "Native evaluator and formatter for the Pkl configuration language";
        source = {
          repo = "apple/pkl";
          tagPrefix = "";
          asset = "pkl-{plat}";
          platforms = {
            aarch64-darwin = "macos-aarch64";
            aarch64-linux = "linux-aarch64";
            x86_64-linux = targets.goDash.x86_64-linux;
          };
        };
      };
      inherit pnpm;
      pnpm_12 = pnpm // {
        mainProgram = "pnpm";
        source = pnpm.source // {
          tagRegex = "^v12\\.";
        };
      };
      pulumi = {
        bin = lib.genAttrs [
          "pulumi"
          "pulumi-language-bun"
          "pulumi-language-dotnet"
          "pulumi-language-go"
          "pulumi-language-nodejs"
          "pulumi-language-pcl"
          "pulumi-language-python"
          "pulumi-language-python-exec"
          "pulumi-resource-pulumi-nodejs"
          "pulumi-resource-pulumi-python"
        ] (bin: "pulumi/${bin}");
        completion = "gen-completion {shell}";
        description = "Infrastructure as code CLI with its language hosts";
        homepage = "https://www.pulumi.com";
        source = {
          repo = "pulumi/pulumi";
          asset = "pulumi-v{ver}-{plat}.tar.gz";
          platforms = targets.node;
        };
      };
      rclone = {
        completion = "completion {shell} -";
        man = [ "rclone.1" ];
        description = "Cloud storage, object store and SFTP transfers from the rclone beta channel";
        homepage = "https://rclone.org/downloads/#beta";
        source = {
          kind = "json";
          url = "https://beta.rclone.org/";
          match.is_dir = true;
          version = [ "name" ];
          prefix = "v";
          suffix = "/";
          versionRegex = "[0-9]+\\.[0-9]+\\.[0-9]+-beta\\.[0-9]+\\.[a-f0-9]+";
          semverSort = true;
          verifyAssets = true;
          unpack = true;
          followPointer = true;
          assetUrl = "https://beta.rclone.org/v{ver}/rclone-v{ver}-{plat}.zip";
          platforms = targets.osx;
        };
      };
      rhino-linux = {
        mainProgram = null;
        hydraPlatforms = [ ];
        description = "Rhino for Linux from McNeel's Debian package, unpacked and patched to run from the store";
        homepage = "https://www.rhino3d.com/";
        source = rhinoRepository // {
          inherit (rhinoDaily) cadence;
          package = "rhino3d";
          versionRegex = "([0-9]+\\.[0-9]+\\.[0-9]+)\\.[0-9]+";
        };
      };
      rhino-sdk-cpp = {
        mainProgram = null;
        description = "Rhino C++ SDK with matching Mac framework stubs";
        homepage = "https://developer.rhino3d.com/guides/cpp/installing-tools-mac/";
        source = rhinoSdk "{month}/rh{series}sdk_" [ "aarch64-darwin" ];
      };
      rhino-sdk-dotnet = {
        mainProgram = null;
        sourceProvenance = [ "binaryBytecode" ];
        description = "NuGet packages of the RhinoCommon, Grasshopper, and Grasshopper 2 assemblies in the Rhino daily";
        homepage = "https://developer.rhino3d.com/guides/rhinocommon/";
        source = rhinoSdk "{day}/rhino_{line}." null;
      };
      rive-cli = {
        mainProgram = "rive";
        description = "Rive scene build, verify, and capture command line";
        homepage = "https://rive.app/";
        source = {
          kind = "json";
          url = "https://releases.rive.app/cli/latest/manifest.json";
          version = [ "version" ];
          asset = {
            path = [ "artifacts" ];
            url = "path";
            digest = "sha256";
            base = "https://releases.rive.app/cli/";
          };
          platforms = {
            inherit (targets.node) aarch64-darwin x86_64-linux;
          };
        };
      };
      single-file-cli = {
        raw = true;
        mainProgram = "single-file";
        description = "Saves a web page with its resources as one HTML file through Chrome";
        source = {
          repo = "gildas-lormeau/single-file-cli";
          asset = "single-file-{plat}";
          bundles = lib.mapAttrs (_: _: "single-file.exe") targets.windows;
          platforms = {
            aarch64-darwin = "aarch64-apple-darwin";
            x86_64-linux = "x86_64-linux";
            aarch64-linux = "aarch64-linux";
          };
        };
      };
      sparkle-tools = {
        mainProgram = "sign_update";
        bin = lib.genAttrs [
          "BinaryDelta"
          "generate_appcast"
          "generate_keys"
          "sign_update"
        ] (b: "bin/${b}");
        description = "Sparkle macOS updater signing and appcast tools";
        homepage = "https://sparkle-project.org/";
        source = {
          repo = "sparkle-project/Sparkle";
          tagPrefix = "";
          unpack = true;
          stripRoot = false;
          asset = "Sparkle-{ver}.tar.xz";
          platforms.aarch64-darwin = "";
        };
      };
      sqlean = {
        mainProgram = null;
        description = "Bundled SQLite extension libraries from SQLean";
        source = {
          repo = "nalgeon/sqlean";
          tagPrefix = "";
          unpack = true;
          stripRoot = false;
          asset = "sqlean-{plat}.zip";
          platforms = targets.node // {
            aarch64-darwin = "macos-arm64";
          };
        };
      };
      swift-section = {
        description = "Swift interface, type metadata, and Objective-C declarations of a Mach-O file or dyld shared cache";
        source = {
          repo = "MxIris-Reverse-Engineering/MachOSwiftSection";
          tagPrefix = "";
          asset = "swift-section-{plat}.zip";
          platforms.aarch64-darwin = "macos-universal";
        };
      };
      swift-toolchain = {
        mainProgram = "swift";
        hydraPlatforms = [ ];
        description = "Swift ${swiftBranch} development snapshot toolchain, a bundle xcrun and xcodebuild select by identifier on macOS";
        homepage = "https://www.swift.org/install/";
        source = swiftSnapshot // {
          assetUrl = "https://download.swift.org/swift-${swiftBranch}-branch/{plat}";
          platforms = {
            aarch64-darwin = "xcode/swift-{ver}/swift-{ver}-osx.pkg";
            aarch64-linux = "ubuntu2404-aarch64/swift-{ver}/swift-{ver}-ubuntu24.04-aarch64.tar.gz";
            x86_64-linux = "ubuntu2404/swift-{ver}/swift-{ver}-ubuntu24.04.tar.gz";
          };
        };
      };
      t3code = {
        mainProgram = "t3";
        bundle = { };
        description = "T3 Code Nightly CLI and agent server";
        homepage = "https://t3.codes";
        source = {
          repo = "pingdotgg/t3code";
          cadence = "nightly";
          tagRegex = "^v.*-nightly\\.";
          asset = "t3-{ver}-{plat}.tar.gz";
          platforms = targets.node;
          bundles.aarch64-darwin-app = "T3-Code-{ver}-arm64.dmg";
        };
      };
      traefik = {
        description = "Cloud-native edge reverse proxy";
        homepage = "https://traefik.io/";
        source = {
          repo = "traefik/traefik";
          asset = "traefik_v{ver}_{plat}.tar.gz";
          platforms = removeAttrs targets.go [ "aarch64-darwin" ];
        };
      };
      tscli = {
        description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
        source = {
          repo = "jaxxstorm/tscli";
          asset = "tscli_{ver}_{plat}.tar.gz";
          bundles = lib.mapAttrs (_: arch: "tscli_{ver}_windows_${arch}.zip") targets.windowsGo;
          platforms = targets.go;
        };
      };
      utiluti = {
        description = "Native macOS file and URL application associations";
        source = {
          repo = "scriptingosx/utiluti";
          asset = "utiluti-{ver}.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      verapdf = {
        sourceProvenance = [ "binaryBytecode" ];
        description = "PDF conformance inspection with veraPDF on Temurin";
        homepage = "https://verapdf.org/";
        source = {
          kind = "xml";
          url = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/maven-metadata.xml";
          xpath = "versioning/latest";
          versionRegex = "[0-9]+\\.[0-9]+\\.[0-9]+";
          assetUrl = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/{ver}/cli-{ver}.jar";
        };
      };
      vl-convert = {
        description = "Vega and Vega-Lite spec export to SVG, PNG, JPEG, and PDF";
        source = {
          repo = "vega/vl-convert";
          unpack = true;
          asset = "vl-convert_{plat}.zip";
          platforms = {
            aarch64-darwin = "osx-arm64";
            x86_64-linux = "linux-64";
            aarch64-linux = "linux-aarch64";
          };
        };
      };
      vtracer = {
        description = "Color raster image to SVG path tracing";
        source = {
          repo = "visioncortex/vtracer";
          tagPrefix = "";
          asset = "vtracer-{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      xcodes = {
        description = "Xcode and simulator runtime installer and switcher over Apple Developer downloads";
        source = {
          repo = "XcodesOrg/xcodes";
          tagPrefix = "";
          asset = "xcodes.zip";
          platforms.aarch64-darwin = "";
        };
      };
      yak = {
        description = "Rhino package manager CLI";
        homepage = "https://developer.rhino3d.com/guides/yak/";
        source = {
          kind = "xml";
          url = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=yak/tools/&delimiter=/";
          xpath = "{http://s3.amazonaws.com/doc/2006-03-01/}CommonPrefixes/{http://s3.amazonaws.com/doc/2006-03-01/}Prefix";
          prefix = "yak/tools/";
          suffix = "/";
          versionRegex = "[0-9]+\\.[0-9]+\\.[0-9]+";
          semverSort = true;
          verifyAssets = true;
          assetUrl = "https://files.mcneel.com/yak/tools/{ver}/{plat}";
          platforms = lib.mapAttrs (
            system: platform:
            "${platform}/yak.${
              {
                darwin = "zip";
                linux = "tar.gz";
              }
              .${platforms.${system}.parsed.kernel.name}
            }"
          ) targets.dotnet;
        };
      };
    };

  # --- [DOTNET_TOOLS] -------------------------------------------------------------------

  dotnetTools = {
    ilspycmd = "ilspycmd.any";
  }
  // lib.genAttrs [
    "dotnet-counters"
    "dotnet-dump"
    "dotnet-stack"
    "dotnet-trace"
  ] lib.id;

  # --- [DOTNET_SDK] ---------------------------------------------------------------------

  dotnetSdk = {
    kind = "json";
    url = "https://aka.ms/dotnet/${lib.versions.major pins.dotnet-sdk.version}.0/daily/productCommit-${targets.dotnet.aarch64-darwin}.json";
    version = [
      "sdk"
      "version"
    ];
    cadence = "stable";
    followPointer = true;
    verifyAssets = true;
    assetUrl = "https://ci.dot.net/public/Sdk/{ver}/dotnet-sdk-{ver}-{plat}";
    digestUrl = "https://ci.dot.net/public-checksums/Sdk/{ver}/dotnet-sdk-{ver}-{plat}.sha512";
    platforms =
      lib.mapAttrs (_: rid: "${rid}.tar.gz") targets.dotnet
      // lib.mapAttrs (_: arch: "win-${arch}.zip") targets.windows;
  };

  # --- [EXTENSION_SOURCES] --------------------------------------------------------------

  extensionSources = {
    pkl-vscode = {
      repo = "apple/pkl-vscode";
      tagPrefix = "";
      asset = "pkl-vscode-{ver}.vsix";
    };
    pkl-lsp = {
      repo = "apple/pkl-lsp";
      tagPrefix = "";
      asset = "pkl-lsp-{ver}.jar";
    };
    zellij-forgot = {
      repo = "karimould/zellij-forgot";
      tagPrefix = "";
      asset = "zellij_forgot.wasm";
    };
    blender-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp313-cp313-macosx_15_0_universal2.whl";
    };
  };

  # --- [GUEST_SOURCES] ------------------------------------------------------------------

  guestSources = {
    win11debloat = {
      repo = "Raphire/Win11Debloat";
      tagPrefix = "";
      asset = "Win11Debloat.zip";
    };
    powershell = {
      repo = "PowerShell/PowerShell";
      asset = "PowerShell-{ver}-win-{plat}.zip";
      platforms = targets.windows;
    };
    mise = {
      repo = "jdx/mise";
      asset = "mise-v{ver}-windows-{plat}.zip";
      platforms = targets.windows;
    };
    qpdf = {
      repo = "qpdf/qpdf";
      asset = "qpdf-{ver}-msvc{plat}.zip";
      platforms = {
        aarch64-windows = "-arm64";
        x86_64-windows = "64";
      };
    };
    vips = {
      repo = "libvips/build-win64-mxe";
      asset = "vips-dev-{plat}-all-{ver}.zip";
      platforms = targets.windows;
    };
    officecli = {
      repo = "iOfficeAI/OfficeCLI";
      asset = "officecli-win-{plat}.exe";
      platforms = targets.windows;
    };
    pdfcpu = {
      repo = "pdfcpu/pdfcpu";
      asset = "pdfcpu_{ver}_Windows_x86_64.zip";
      platforms = targets.windows;
    };
    czkawka = {
      repo = "qarmin/czkawka";
      tagPrefix = "";
      asset = "windows_czkawka_cli.exe";
      platforms = targets.windows;
    };
    cua-driver = {
      repo = "trycua/cua";
      tagPrefix = "cua-driver-rs-v";
      asset = "cua-driver-rs-{ver}-windows-{plat}-cli.zip";
      platforms = targets.windows // {
        x86_64-windows = "x86_64";
      };
    };
    ffmpeg = {
      repo = "GyanD/codexffmpeg";
      tagPrefix = "";
      tagRegex = "^[0-9.]+$";
      asset = "ffmpeg-{ver}-full_build.zip";
      platforms = targets.windows;
    };
    google-cloud-cli = {
      kind = "json";
      url = "https://dl.google.com/dl/cloudsdk/channels/rapid/components-2.json";
      version = [ "version" ];
      verifyAssets = true;
      assetUrl = "https://storage.googleapis.com/cloud-sdk-release/google-cloud-sdk-{ver}-windows-x86_64-bundled-python.zip";
      platforms = targets.windows;
    };
    imagemagick = {
      repo = "ImageMagick/ImageMagick";
      tagPrefix = "";
      asset = "ImageMagick-{ver}-portable-Q16-HDRI-{plat}.7z";
      platforms = targets.windows;
    };
    mcp-muxer = {
      repo = "bsamiee/Rasm";
      tagPrefix = "mcp_muxer@";
      asset = "mcp-muxer-{plat}";
      platforms =
        targets.rustGnu // lib.mapAttrs (_: cpu: "${cpu}-pc-windows-gnullvm.exe") targets.windowsCpu;
    };
    mutool = {
      repo = "ArtifexSoftware/mupdf-downloads";
      tagPrefix = "";
      asset = "mupdf-{ver}-windows.zip";
      platforms = targets.windows;
    };
    onepassword-cli = {
      kind = "json";
      url = "https://app-updates.agilebits.com/check/1/0/CLI2/en/2.0.0/N";
      version = [ "version" ];
      verifyAssets = true;
      assetUrl = "https://cache.agilebits.com/dist/1P/op2/pkg/v{ver}/op_windows_amd64_v{ver}.zip";
      platforms = targets.windows;
    };
    resvg = {
      repo = "linebender/resvg";
      asset = "resvg-win-{plat}.zip";
      platforms = targets.windowsCpu;
    };
    noto-naskh-arabic = {
      repo = "notofonts/arabic";
      tagPrefix = "NotoNaskhArabic-v";
      asset = "NotoNaskhArabic-v{ver}.zip";
    };
    noto-sans-arabic = {
      repo = "notofonts/arabic";
      tagPrefix = "NotoSansArabic-v";
      asset = "NotoSansArabic-v{ver}.zip";
    };
    geist = {
      repo = "vercel/geist-font";
      asset = "geist-font-v{ver}.zip";
    };
    symbols = {
      repo = "ryanoasis/nerd-fonts";
      asset = "NerdFontsSymbolsOnly.zip";
    };
    scheherazade = {
      repo = "silnrsi/font-scheherazade";
      asset = "ScheherazadeNew-{ver}.zip";
    };
  };

  # --- [MODEL_SOURCES] ------------------------------------------------------------------

  modelSources = {
    qwen4-35b-a3b = {
      kind = "huggingface";
      repo = "SC117/Qwen4-35B-A3B-abliterated-UD-GGUF";
      file = "mmproj-BF16.gguf";
      followPointer = true;
    };
    whisper-large-v3-turbo = {
      kind = "huggingface";
      repo = "ggerganov/whisper.cpp";
      file = "ggml-large-v3-turbo-q5_0.bin";
      followPointer = true;
    };
    whisper-vad = {
      kind = "huggingface";
      repo = "ggml-org/whisper-vad";
      fileRegex = "ggml-silero-v([0-9.]+)\\.bin";
    };
  };

  # --- [GRAFANA_PLUGINS] ----------------------------------------------------------------

  grafanaPlugins = {
    jaeger = removeAttrs targets.goDash [ "aarch64-darwin" ];
    victoriametrics-logs-datasource."" = "any";
  };
  grafanaPluginSources = lib.mapAttrs' (
    id: platforms:
    lib.nameValuePair "grafana-plugin-${id}" {
      kind = "json";
      url = "https://grafana.com/api/plugins/${id}/versions";
      items = [ "items" ];
      match.status = "active";
      version = [ "version" ];
      semverSort = true;
      asset = {
        path = [ "packages" ];
        url = "downloadUrl";
        digest = "sha256";
      };
      inherit platforms;
    }
  ) grafanaPlugins;

  # --- [SOURCES] ------------------------------------------------------------------------

  nugetSource = id: {
    kind = "json";
    url = "https://api.nuget.org/v3-flatcontainer/${id}/index.json";
    items = [ "versions" ];
    semverSort = true;
    assetUrl = "https://api.nuget.org/v3-flatcontainer/${id}/{ver}/${id}.{ver}.nupkg";
  };
  sources = lib.mapAttrs (_: source: { kind = "github"; } // source) (
    lib.mapAttrs (_: def: def.source) packageDefs
    // lib.genAttrs psModules (
      id:
      let
        odata = "http://schemas.microsoft.com/ado/2007/08/dataservices";
      in
      {
        kind = "xml";
        url = "https://www.powershellgallery.com/api/v2/Packages()?$filter=Id%20eq%20%27${id}%27%20and%20IsAbsoluteLatestVersion";
        xpath = "{http://www.w3.org/2005/Atom}entry/{${odata}/metadata}properties";
        versionXpath = "{${odata}}Version";
        digestXpath = "{${odata}}PackageHash";
        algorithmXpath = "{${odata}}PackageHashAlgorithm";
        assetUrl = "https://www.powershellgallery.com/api/v2/package/${id}/{ver}";
      }
    )
    // extensionSources
    // grafanaPluginSources
    // guestSources
    // modelSources
    // {
      dotnet-sdk = dotnetSdk;
      expression = {
        kind = "pypi";
        pkg = "expression";
        wheel = "py3-none-any.whl";
      };
      llama-cpp = {
        repo = "ggml-org/llama.cpp";
        tagPrefix = "b";
        tagRegex = "^b[0-9]+$";
        platforms = {
          cuda-12-cudart = "^cudart-llama-b[0-9]+-bin-ubuntu-cuda-(12\\.[0-9]+)-x64\\.tar\\.gz$";
          cuda-12-llama = "^llama-b[0-9]+-bin-ubuntu-cuda-(12\\.[0-9]+)-x64\\.tar\\.gz$";
          cuda-13-cudart = "^cudart-llama-b[0-9]+-bin-ubuntu-cuda-(13\\.[0-9]+)-x64\\.tar\\.gz$";
          cuda-13-llama = "^llama-b[0-9]+-bin-ubuntu-cuda-(13\\.[0-9]+)-x64\\.tar\\.gz$";
        };
      };
      rhino-daily = rhinoDaily;
      rhino-xcode = rhinoProject;
      swift-host-sources = swiftHostSources;
    }
    // lib.genAttrs [
      "grasshopper"
      "grasshopper2"
      "rhinocommon"
    ] nugetSource
    // lib.mapAttrs (_: nugetName: nugetSource (lib.toLower nugetName)) dotnetTools
  );
in

# --- [MANIFEST] -------------------------------------------------------------------------

{
  inherit pins sources;

  recipes = lib.filesystem.packagesFromDirectoryRecursive {
    callPackage = lib.const;
    directory = ../../packages;
  };

  packages = lib.mapAttrs (
    name: def:
    {
      mainProgram = name;
    }
    // lib.optionalAttrs (def.source ? repo && (def.source.kind or "github") == "github") {
      homepage = "https://github.com/${def.source.repo}";
    }
    // pins.${name}
    // def
    // {
      source = sources.${name};
    }
  ) packageDefs;

  tools.powershell = lib.genAttrs psModules (name: pins.${name} // { inherit name; });
  tools.dotnet = lib.mapAttrs (name: nugetName: pins.${name} // { inherit nugetName; }) dotnetTools;
  grafanaPlugins = lib.mapAttrs (id: _: pins."grafana-plugin-${id}") grafanaPlugins;
}
