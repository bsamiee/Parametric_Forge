{ lib }:
let
  pins = lib.importJSON ./pins.json;

  # --- [TARGETS] ------------------------------------------------------------------------

  targets = rec {
    rust = {
      aarch64-darwin = "aarch64-apple-darwin";
      x86_64-linux = "x86_64-unknown-linux-musl";
      aarch64-linux = "aarch64-unknown-linux-musl";
    };
    rustGnu = lib.mapAttrs (_: lib.replaceStrings [ "musl" ] [ "gnu" ]) rust;
    go = {
      aarch64-darwin = "darwin_arm64";
      x86_64-linux = "linux_amd64";
      aarch64-linux = "linux_arm64";
    };
    goDash = lib.mapAttrs (_: lib.replaceStrings [ "_" ] [ "-" ]) go;
    osx = goDash // {
      aarch64-darwin = "osx-arm64";
    };
    dotnet = osx // {
      x86_64-linux = "linux-x64";
    };
  };

  # --- [POWERSHELL_MODULES] -------------------------------------------------------------

  psModules = {
    ExchangeOnlineManagement = "exchange-online-management";
    MicrosoftTeams = "microsoft-teams-module";
    "PnP.PowerShell" = "pnp-powershell";
  };

  # --- [MAVEN_JARS] ---------------------------------------------------------------------

  mavenBase = "https://maven-central.storage-download.googleapis.com/maven2";
  mavenJar =
    {
      path,
      artifact,
      license,
      homepage,
      description,
    }:
    {
      jar = true;
      mainProgram = null;
      sourceProvenance = [ "binaryBytecode" ];
      inherit license homepage description;
      source = {
        kind = "webpage";
        url = "${mavenBase}/${path}/maven-metadata.xml";
        regex = "<release>([^<]+)</release>";
        assetUrl = "${mavenBase}/${path}/{ver}/${artifact}";
      };
    };
  mavenJars = {
    checker-qual = mavenJar {
      path = "org/checkerframework/checker-qual";
      artifact = "checker-qual-{ver}.jar";
      license = "mit";
      homepage = "https://checkerframework.org/";
      description = "Checker Framework type qualifier annotations";
    };
    dataflow-errorprone = mavenJar {
      path = "io/github/eisop/dataflow-errorprone";
      artifact = "dataflow-errorprone-{ver}.jar";
      license = "gpl2Plus";
      homepage = "https://github.com/eisop/checker-framework";
      description = "EISOP Checker Framework dataflow analysis for Error Prone";
    };
    dataflow-nullaway = mavenJar {
      path = "org/checkerframework/dataflow-nullaway";
      artifact = "dataflow-nullaway-{ver}.jar";
      license = "gpl2Plus";
      homepage = "https://checkerframework.org/";
      description = "Checker Framework dataflow analysis for NullAway";
    };
    error-prone = mavenJar {
      path = "com/google/errorprone/error_prone_core";
      artifact = "error_prone_core-{ver}-with-dependencies.jar";
      license = "asl20";
      homepage = "https://errorprone.info/";
      description = "Google Error Prone javac static analysis plugin";
    };
    jspecify = mavenJar {
      path = "org/jspecify/jspecify";
      artifact = "jspecify-{ver}.jar";
      license = "asl20";
      homepage = "https://jspecify.dev/";
      description = "JSpecify standard Java nullness annotations";
    };
    nullaway = mavenJar {
      path = "com/uber/nullaway/nullaway";
      artifact = "nullaway-{ver}.jar";
      license = "mit";
      homepage = "https://github.com/uber/NullAway";
      description = "Uber NullAway nullness checker plugin for Error Prone";
    };
  };

  # --- [RELEASES] -----------------------------------------------------------------------

  packageDefs = mavenJars // {
    app-store-connect = {
      raw = true;
      mainProgram = "asc";
      license = "mit";
      description = "App Store Connect CLI for managing releases, TestFlight, metadata, and signing";
      source = {
        kind = "github";
        repo = "rudrankriyam/App-Store-Connect-CLI";
        tagPrefix = "";
        asset = "asc_{ver}_{plat}";
        platforms.aarch64-darwin = "macOS_arm64";
      };
    };
    awscli2 = {
      mainProgram = "aws";
      license = "asl20";
      description = "AWS Command Line Interface v2, the official bundled installer build";
      homepage = "https://aws.amazon.com/cli/";
      source = {
        kind = "webpage";
        url = "https://raw.githubusercontent.com/aws/aws-cli/v2/CHANGELOG.rst";
        regex = "\n(2\\.[0-9]+\\.[0-9]+)\n=";
        assetUrl = "https://awscli.amazonaws.com/AWSCLIV2-{ver}.pkg";
        platforms.aarch64-darwin = "";
      };
    };
    bambu = {
      versionCheckArg = "version";
      license = "mit";
      description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
      source = {
        kind = "github";
        repo = "voska/bambu";
        asset = "bambu_{ver}_{plat}.tar.gz";
        platforms = targets.go;
      };
    };
    blender-daily-linux = {
      bundle = { };
      mainProgram = "blender";
      # Alpha version string diverges from blender --version and headless Linux lacks X11/GL
      versionCheck = false;
      license = "gpl3Plus";
      description = "Blender daily alpha release for headless Linux CI";
      homepage = "https://builder.blender.org/";
      source = {
        kind = "blender-daily";
        url = "https://builder.blender.org/download/daily/archive/?format=json&v=1";
        unpack = true;
        followPointer = true;
      };
    };
    blender-ext = {
      raw = true;
      mainProgram = "blender_ext.py";
      versionCheck = false;
      sourceProvenance = [ "fromSource" ];
      license = "gpl3Plus";
      description = "Blender extensions CLI helper script";
      source = {
        kind = "github-tag";
        repo = "blender/blender";
        tagRegex = "^v[0-9]+\\.[0-9]+\\.[0-9]+$";
        semverSort = true;
        assetUrl = "https://raw.githubusercontent.com/blender/blender/v{ver}/scripts/addons_core/bl_pkg/cli/blender_ext.py";
      };
    };
    bottom = {
      # Nightly tags start with a commit hash, which parseDrvName otherwise splits into the name
      version = "0-nightly-${pins.bottom.version}";
      mainProgram = "btm";
      versionCheck = false;
      license = "mit";
      description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
      source = {
        kind = "github";
        repo = "ClementTsang/bottom";
        tagPrefix = "nightly-";
        followPointer = true;
        asset = "bottom_{plat}.tar.gz";
        platforms = targets.rust;
      };
    };
    cargo-dylint = {
      versionCheckArg = [
        "dylint"
        "--version"
      ];
      license = [
        "asl20"
        "mit"
      ];
      description = "Tool for running Rust lints from dynamic libraries";
      source = {
        kind = "github";
        repo = "trailofbits/dylint";
        unpack = true;
        asset = "cargo-dylint-{plat}-v{ver}.tar.gz";
        platforms = targets.rustGnu;
      };
    };
    cargo-nextest = {
      license = [
        "asl20"
        "mit"
      ];
      description = "Next-generation test runner for Rust";
      homepage = "https://nexte.st/";
      source = {
        kind = "github";
        repo = "nextest-rs/nextest";
        tagPrefix = "cargo-nextest-";
        asset = "cargo-nextest-{ver}-{plat}.tar.gz";
        platforms = targets.rust // {
          aarch64-darwin = "universal-apple-darwin";
        };
      };
    };
    cargo-zigbuild = {
      license = "mit";
      description = "Compile Cargo project with zig as linker";
      source = {
        kind = "github";
        repo = "rust-cross/cargo-zigbuild";
        unpack = true;
        asset = "cargo-zigbuild-{plat}.tar.xz";
        platforms = targets.rustGnu;
      };
    };
    chrome-devtools-mcp = {
      mainProgram = "chrome-devtools";
      license = "asl20";
      description = "MCP server and CLI for Chrome DevTools";
      homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
      source = {
        kind = "npm";
        pkg = "chrome-devtools-mcp";
      };
    };
    codelldb = {
      versionCheck = false;
      license = "mit";
      description = "Native LLDB debug adapter for VS Code and DAP clients";
      source = {
        kind = "github";
        repo = "vadimcn/codelldb";
        asset = "codelldb-{plat}.vsix";
        platforms = {
          aarch64-darwin = "darwin-arm64";
          x86_64-linux = "linux-x64";
          aarch64-linux = "linux-arm64";
        };
      };
    };
    curl-impersonate = {
      stripRoot = false;
      mainProgram = null;
      license = "mit";
      description = "curl build that sends browser TLS and HTTP/2 fingerprints";
      source = {
        kind = "github";
        repo = "lexiforest/curl-impersonate";
        unpack = true;
        asset = "curl-impersonate-v{ver}.{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "arm64-macos";
          x86_64-linux = "x86_64-linux-musl";
          aarch64-linux = "aarch64-linux-musl";
        };
      };
    };
    diffenator3 = {
      bin = lib.genAttrs [ "diffenator3" "diff3proof" ] lib.id;
      license = "asl20";
      description = "Font version comparison over tables, kerning, glyphs, and rendered words";
      source = {
        kind = "github";
        repo = "googlefonts/diffenator3";
        prerelease = false;
        unpack = true;
        asset = "diffenator3-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-gnu";
        };
      };
    };
    dncdbg = {
      bundle = { };
      license = "mit";
      description = "Managed .NET Core debugger with MI and DAP support";
      source = {
        kind = "github";
        repo = "viewizard/dncdbg";
        unpack = true;
        asset = "dncdbg-{ver}-{plat}";
        platforms = {
          aarch64-darwin = "macos-arm64.zip";
          x86_64-linux = "linux-x64.tar.gz";
          aarch64-linux = "linux-arm64.tar.gz";
        };
      };
    };
    doctl = {
      versionCheckArg = "version";
      completion = "completion {shell}";
      license = "asl20";
      description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
      source = {
        kind = "github";
        repo = "digitalocean/doctl";
        asset = "doctl-{ver}-{plat}.tar.gz";
        platforms = targets.goDash;
      };
    };
    duckdb = {
      license = "mit";
      description = "In-process analytical SQL database CLI";
      homepage = "https://duckdb.org/";
      source = {
        kind = "duckdb";
        repo = "duckdb/duckdb";
        extensions = [
          "spatial"
          "excel"
          "httpfs"
          "sqlite_scanner"
          "fts"
          "avro"
          "aws"
          "delta"
          "ducklake"
          "iceberg"
          "vss"
          "ui"
          "quack"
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
      license = "bsd3";
      description = "Whole building energy simulation runtime";
      homepage = "https://energyplus.net";
      source = {
        kind = "github";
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
    fontc = {
      license = "asl20";
      description = "Font compiler from UFO, Glyphs, and designspace sources";
      source = {
        kind = "github";
        repo = "googlefonts/fontc";
        tagPrefix = "fontc-v";
        asset = "fontc-{plat}.tar.gz";
        platforms = targets.rust;
      };
    };
    fontspector = {
      license = "asl20";
      description = "Rust font quality assurance checker";
      source = {
        kind = "github";
        repo = "fonttools/fontspector";
        tagPrefix = "fontspector-v";
        unpack = true;
        asset = "fontspector-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-gnu";
        };
      };
    };
    gam = {
      bundle = { };
      versionCheckArg = "version";
      license = "asl20";
      description = "Google Workspace administration command-line client";
      source = {
        kind = "github";
        repo = "GAM-team/GAM";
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
      license = "asl20";
      description = "Gemini Interactions API command-line client for generation, media analysis, files, and managed agents";
      source = {
        kind = "github";
        repo = "google-gemini/gemini-api-cli";
        asset = "gemini-api_{plat}.tar.gz";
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
      license = "mit";
      description = "Higgsfield CLI: image, video, and marketing generation on a Higgsfield plan";
      source = {
        kind = "github";
        repo = "higgsfield-ai/cli";
        prerelease = false;
        asset = "hf_{ver}_{plat}.tar.gz";
        platforms = targets.go;
      };
    };
    hk = {
      license = "mit";
      description = "Git hook and project lint manager";
      homepage = "https://hk.jdx.dev/";
      source = {
        kind = "github";
        repo = "jdx/hk";
        asset = "hk-{plat}.tar.gz";
        platforms = targets.rustGnu;
      };
    };
    hostinger = {
      versionCheckArg = "version";
      completion = "completion {shell}";
      man = [ "manpages/*.1" ];
      license = "mit";
      description = "Hostinger API command-line client for VPS, DNS, domains, mail, and hosting";
      source = {
        kind = "github";
        repo = "hostinger/api-cli";
        asset = "hostinger-{ver}-{plat}.tar.gz";
        platforms = targets.goDash;
      };
    };
    ifcconvert = {
      bundle = { };
      stripRoot = false;
      mainProgram = "IfcConvert";
      license = "lgpl3Plus";
      description = "IFC geometry to glTF, OBJ, SVG, and STEP";
      homepage = "https://ifcopenshell.org";
      source = {
        kind = "github";
        repo = "IfcOpenShell/IfcOpenShell";
        tagPrefix = "ifcconvert-";
        unpack = true;
        asset = "ifcconvert-{ver}-{plat}.zip";
        platforms = {
          aarch64-darwin = "macosm164";
          x86_64-linux = "linux64";
          aarch64-linux = "linuxarm64";
        };
      };
    };
    jscpd = {
      license = "mit";
      description = "Copy/paste detector for source code";
      source = {
        kind = "github";
        repo = "kucherenko/jscpd";
        asset = "jscpd-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin-arm64";
          x86_64-linux = "linux-x64-gnu";
          aarch64-linux = "linux-arm64-gnu";
        };
      };
    };
    macmon = {
      stripRoot = false;
      license = "mit";
      description = "Apple Silicon CPU, GPU, ANE, power, disk, network, and battery monitor without sudo";
      source = {
        kind = "github";
        repo = "vladkens/macmon";
        prerelease = false;
        unpack = true;
        asset = "macmon-v{ver}-{plat}.tar.gz";
        platforms.aarch64-darwin = "aarch64-apple-darwin";
      };
    };
    metal-analyzer = {
      license = "mit";
      description = "Static analyzer for Metal shaders";
      source = {
        kind = "github";
        repo = "computer-graphics-tools/metal-analyzer";
        tagPrefix = "";
        asset = "metal-analyzer-{plat}.tar.gz";
        platforms.aarch64-darwin = "aarch64-apple-darwin";
      };
    };
    mise = {
      bin.mise = "mise/bin/mise";
      man = [ "mise/man/man1/mise.1" ];
      license = "mit";
      description = "Polyglot tool version manager and task runner (prebuilt release)";
      homepage = "https://mise.jdx.dev";
      source = {
        kind = "github";
        repo = "jdx/mise";
        prerelease = false;
        tagRegex = "^v[0-9]+\\.[0-9]+\\.[0-9]+$";
        asset = "mise-v{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "macos-arm64";
          x86_64-linux = "linux-x64-musl";
          aarch64-linux = "linux-arm64-musl";
        };
      };
    };
    mq = {
      raw = true;
      completion = "completion {shell}";
      license = "mit";
      description = "jq-style queries and edits over Markdown structure";
      homepage = "https://mqlang.org/";
      source = {
        kind = "github";
        repo = "harehare/mq";
        asset = "mq-{plat}";
        platforms = targets.rust;
      };
    };
    niks3-cli = {
      bin = {
        niks3 = "niks3";
        niks3-hook = "niks3-hook";
      };
      mainProgram = "niks3";
      versionCheck = false;
      license = "mit";
      description = "Client and post-build upload hook for the niks3 Nix binary cache";
      source = {
        kind = "github";
        repo = "Mic92/niks3";
        asset = "niks3_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "Darwin_arm64";
          x86_64-linux = "Linux_x86_64";
          aarch64-linux = "Linux_arm64";
        };
      };
    };
    nx-cache-server = {
      raw = true;
      mainProgram = "nx-cache-aws";
      versionCheck = false;
      license = "asl20";
      description = "Nx remote cache server over S3-compatible object storage";
      source = {
        kind = "github";
        repo = "nxcite/nx-cache-server";
        # A service derby runs tracks stable releases alone
        prerelease = false;
        asset = "nx-cache-aws-v{ver}-{plat}";
        platforms = {
          x86_64-linux = "linux-x86_64";
          aarch64-linux = "linux-arm64";
        };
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
      license = "bsd3";
      description = "OpenStudio SDK and CLI for whole-building energy modeling";
      homepage = "https://openstudio.net";
      source = {
        kind = "github";
        repo = "NatLabRockies/OpenStudio";
        unpack = true;
        platforms.aarch64-darwin = "-Darwin-arm64\\.tar\\.gz$";
      };
    };
    oxfmt = {
      bin.oxfmt = "oxfmt-*";
      license = "mit";
      description = "Oxc formatter for the JavaScript ecosystem and JSON";
      homepage = "https://oxc.rs/docs/guide/usage/formatter";
      source = {
        kind = "github";
        repo = "oxc-project/oxc";
        tagPrefix = "oxfmt_v";
        asset = "oxfmt-{plat}.tar.gz";
        platforms = targets.rust;
      };
    };
    pandoc = {
      license = "gpl2Plus";
      description = "Universal document converter";
      homepage = "https://pandoc.org/";
      source = {
        kind = "github";
        repo = "jgm/pandoc";
        tagPrefix = "";
        unpack = true;
        asset = "pandoc-{ver}-{plat}";
        platforms = {
          aarch64-darwin = "arm64-macOS.zip";
          x86_64-linux = "linux-amd64.tar.gz";
          aarch64-linux = "linux-arm64.tar.gz";
        };
      };
    };
    pdfm-mcp = {
      license = "mit";
      description = "Parallels Desktop MCP server for VM power, guest exec, input, screen capture, snapshots, and settings";
      source = {
        kind = "github";
        repo = "Parallels/pdfm-mcp";
        asset = "pdfm-mcp_{ver}_{plat}.tar.gz";
        platforms.aarch64-darwin = "darwin_universal";
      };
    };
    pnpm = {
      bundle = { };
      stripRoot = false;
      license = "mit";
      description = "Fast, disk space efficient package manager";
      homepage = "https://pnpm.io";
      source = {
        kind = "github";
        repo = "pnpm/pnpm";
        semverSort = true;
        unpack = true;
        asset = "pnpm-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin-arm64";
          aarch64-linux = "linux-arm64";
          x86_64-linux = "linux-x64";
        };
      };
    };
    powershell = {
      mainProgram = "pwsh";
      license = "mit";
      description = "Cross-platform shell and scripting language based on .NET, bundled with M365 modules";
      homepage = "https://microsoft.com/PowerShell";
      modules = lib.mapAttrs (_: pin: pins.${pin}) psModules;
      source = {
        kind = "github";
        repo = "PowerShell/PowerShell";
        tagRegex = "^v[0-9.]+(-[a-z]+\\.[0-9]+)?$";
        semverSort = true;
        asset = "powershell-{ver}-{plat}.tar.gz";
        platforms = targets.dotnet;
      };
    };
    rclone = {
      completion = "completion {shell} -";
      man = [ "rclone.1" ];
      versionCheck = false;
      license = "mit";
      description = "rclone beta build of each master commit: cloud, object-store, and SFTP remotes";
      homepage = "https://rclone.org/downloads/#beta";
      source = {
        kind = "webpage";
        url = "https://beta.rclone.org/version.txt";
        regex = "rclone v(\\S+)";
        unpack = true;
        followPointer = true;
        assetUrl = "https://beta.rclone.org/v{ver}/rclone-v{ver}-{plat}.zip";
        platforms = targets.osx;
      };
    };
    rhino-sdk-cpp = {
      mainProgram = null;
      license = "unfree";
      description = "McNeel Rhino C++ SDK headers";
      source = {
        kind = "github-tag";
        repo = "mcneel/rhino_sdk_cpp";
        tagRegex = "^v9\\.2\\.[0-9]+\\.[0-9]+$";
        semverSort = true;
        unpack = true;
        assetUrl = "https://github.com/mcneel/rhino_sdk_cpp/archive/refs/tags/v{ver}.tar.gz";
        platforms.aarch64-darwin = "";
      };
    };
    rive-cli = {
      mainProgram = "rive";
      license = "unfree";
      description = "Rive scene build, verify, and capture command line";
      homepage = "https://rive.app/";
      source = {
        kind = "webpage";
        url = "https://releases.rive.app/cli/latest/manifest.json";
        regex = "\"version\"\\s*:\\s*\"([^\"]+)\"";
        assetUrl = "https://releases.rive.app/cli/v{ver}/rive-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "macos-arm64";
          x86_64-linux = "linux-x64";
        };
      };
    };
    ryl = {
      license = "mit";
      description = "Fast YAML linter";
      source = {
        kind = "github";
        repo = "owenlamont/ryl";
        asset = "ryl-{plat}.tar.gz";
        platforms = targets.rustGnu;
      };
    };
    single-file-cli = {
      raw = true;
      mainProgram = "single-file";
      license = "agpl3Plus";
      description = "Saves a web page with its resources as one HTML file through Chrome";
      source = {
        kind = "github";
        repo = "gildas-lormeau/single-file-cli";
        asset = "single-file-{plat}";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-linux";
          aarch64-linux = "aarch64-linux";
        };
      };
    };
    sparkle-tools = {
      stripRoot = false;
      mainProgram = "sign_update";
      versionCheck = false;
      bin = lib.genAttrs [
        "BinaryDelta"
        "generate_appcast"
        "generate_keys"
        "sign_update"
      ] (b: "bin/${b}");
      license = "mit";
      description = "Sparkle macOS updater signing and appcast tools";
      homepage = "https://sparkle-project.org/";
      source = {
        kind = "github";
        repo = "sparkle-project/Sparkle";
        tagPrefix = "";
        unpack = true;
        asset = "Sparkle-{ver}.tar.xz";
        platforms.aarch64-darwin = "";
      };
    };
    sqlean = {
      stripRoot = false;
      mainProgram = null;
      license = "mit";
      description = "Bundled SQLite extension libraries from SQLean";
      source = {
        kind = "github";
        repo = "nalgeon/sqlean";
        tagPrefix = "";
        unpack = true;
        asset = "sqlean-{plat}.zip";
        platforms = {
          aarch64-darwin = "macos-arm64";
          x86_64-linux = "linux-x64";
          aarch64-linux = "linux-arm64";
        };
      };
    };
    swift-section = {
      license = "mit";
      description = "Swift interface, type metadata, and Objective-C declarations of a Mach-O file or dyld shared cache";
      source = {
        kind = "github";
        repo = "MxIris-Reverse-Engineering/MachOSwiftSection";
        prerelease = false;
        tagPrefix = "";
        asset = "swift-section-{plat}.zip";
        platforms.aarch64-darwin = "macos-universal";
      };
    };
    tscli = {
      license = "mit";
      description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
      source = {
        kind = "github";
        repo = "jaxxstorm/tscli";
        asset = "tscli_{ver}_{plat}.tar.gz";
        platforms = targets.go;
      };
    };
    utiluti = {
      license = "asl20";
      description = "Native macOS file and URL application associations";
      source = {
        kind = "github";
        repo = "scriptingosx/utiluti";
        asset = "utiluti-{ver}.pkg";
        platforms.aarch64-darwin = "";
      };
    };
    verapdf = {
      sourceProvenance = [ "binaryBytecode" ];
      versionCheck = false;
      license = "mpl20";
      description = "Current veraPDF conformance inspection on the current Temurin Java runtime";
      homepage = "https://verapdf.org/";
      source = {
        kind = "webpage";
        url = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/maven-metadata.xml";
        regex = "<latest>([0-9]+\\.[0-9]+\\.[0-9]+)</latest>";
        assetUrl = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/{ver}/cli-{ver}.jar";
      };
    };
    vl-convert = {
      license = "bsd3";
      description = "Vega and Vega-Lite spec export to SVG, PNG, JPEG, and PDF";
      source = {
        kind = "github";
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
      license = "mit";
      description = "Color raster image to SVG path tracing";
      source = {
        kind = "github";
        repo = "visioncortex/vtracer";
        tagPrefix = "";
        asset = "vtracer-{plat}.tar.gz";
        platforms = targets.rust;
      };
    };
    xcodes = {
      versionCheck = false;
      license = "mit";
      description = "Xcode and simulator runtime installer and switcher over Apple Developer downloads";
      source = {
        kind = "github";
        repo = "XcodesOrg/xcodes";
        tagPrefix = "";
        asset = "xcodes.zip";
        platforms.aarch64-darwin = "";
      };
    };
    yak = {
      raw = true;
      versionCheckArg = "version";
      license = "unfree";
      description = "Rhino package manager CLI";
      homepage = "https://developer.rhino3d.com/guides/yak/";
      source = {
        kind = "webpage";
        url = "https://s3.amazonaws.com/files.na.mcneel.com/?prefix=yak/tools/";
        regex = "<Key>yak/tools/([0-9]+\\.[0-9]+\\.[0-9]+)/osx-arm64/yak</Key>";
        semverSort = true;
        assetUrl = "https://files.mcneel.com/yak/tools/{ver}/{plat}/yak";
        platforms = targets.dotnet;
      };
    };
  };

  # --- [DOTNET_TOOLS] -------------------------------------------------------------------

  dotnetToolDefs = {
    "Microsoft.AITools.BinlogMcp" = {
      pin = "binlog-mcp";
      commands = [ "binlog-mcp" ];
    };
    "RoslynCodeLens.Mcp" = {
      pin = "roslyn-codelens-mcp";
      commands = [ "roslyn-codelens-mcp" ];
    };
    "ilspycmd.any" = {
      pin = "ilspycmd";
      commands = [ "ilspycmd" ];
      envOnly = true;
    };
  }
  //
    lib.genAttrs
      [
        "dotnet-counters"
        "dotnet-dump"
        "dotnet-stack"
        "dotnet-trace"
      ]
      (name: {
        pin = name;
        commands = [ name ];
        envOnly = true;
      });

  # --- [EXTENSION_SOURCES] --------------------------------------------------------------

  extensionSources = {
    # Apple publishes the Pkl extension on GitHub alone, outside the Marketplace and Open VSX
    pkl-vscode = {
      kind = "github";
      repo = "apple/pkl-vscode";
      tagPrefix = "";
      asset = "pkl-vscode-{ver}.vsix";
    };
    zellij-forgot = {
      kind = "github";
      repo = "karimould/zellij-forgot";
      tagPrefix = "";
      asset = "zellij_forgot.wasm";
    };
    blender-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp313-cp313-macosx_15_0_universal2.whl";
    };
    unreal-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp311-cp311-macosx_15_0_universal2.whl";
    };
    # Official Node build container jobs run from the runner's externals, which a /nix/store link cannot reach
    github-runner-node24 = {
      kind = "webpage";
      url = "https://nodejs.org/dist/index.json";
      regex = "\"version\":\"v(24\\.[0-9]+\\.[0-9]+)\"";
      unpack = true;
      assetUrl = "https://nodejs.org/dist/v{ver}/node-v{ver}-{plat}.tar.xz";
      platforms = {
        x86_64-linux = "linux-x64";
        aarch64-linux = "linux-arm64";
      };
    };
    extendscript-debug = {
      kind = "webpage";
      url = "https://marketplace.visualstudio.com/items?itemName=adobe.extendscript-debug";
      regex = "\"version\":\"([0-9]+\\.[0-9]+\\.[0-9]+)\"";
      semverSort = true;
      assetUrl = "https://adobe.gallery.vsassets.io/_apis/public/gallery/publisher/adobe/extension/extendscript-debug/{ver}/assetbyname/Microsoft.VisualStudio.Services.VSIXPackage";
    };
    blender-mcp = {
      kind = "git";
      url = "https://projects.blender.org/lab/blender_mcp.git";
      archiveUrl = "https://projects.blender.org/api/v1/repos/lab/blender_mcp/archive/{ver}.tar.gz";
      unpack = true;
      followPointer = true;
    };
  };
in

# --- [MANIFEST] -------------------------------------------------------------------------

{
  inherit pins;

  sources =
    lib.mapAttrs (_: def: def.source) packageDefs
    // lib.mapAttrs' (
      id: pin:
      lib.nameValuePair pin {
        kind = "webpage";
        url = "https://www.powershellgallery.com/api/v2/Packages()?$filter=Id%20eq%20%27${id}%27%20and%20IsAbsoluteLatestVersion";
        regex = "<d:Version>([^<\\s]+)</d:Version>";
        assetUrl = "https://www.powershellgallery.com/api/v2/package/${id}/{ver}";
      }
    ) psModules
    // extensionSources
    // lib.mapAttrs' (
      name: def:
      lib.nameValuePair def.pin {
        kind = "nuget";
        id = lib.toLower name;
      }
    ) dotnetToolDefs;

  packages = lib.mapAttrs (
    name: def:
    {
      mainProgram = name;
    }
    // lib.optionalAttrs (def.source ? repo) { homepage = "https://github.com/${def.source.repo}"; }
    // pins.${name}
    // def
  ) packageDefs;

  tools = {
    dotnet = lib.mapAttrs (_: def: removeAttrs def [ "pin" ] // pins.${def.pin}) dotnetToolDefs;
  };
}
