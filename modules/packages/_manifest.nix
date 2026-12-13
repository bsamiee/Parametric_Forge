{ lib }:
let
  pins = lib.importJSON ./pins.json;

  # --- [TARGETS] ------------------------------------------------------------------------

  platforms = lib.genAttrs [ "aarch64-darwin" "aarch64-linux" "x86_64-linux" ] lib.systems.elaborate;
  targets = rec {
    rustGnu = lib.mapAttrs (_: platform: platform.rust.cargoShortTarget) platforms;
    rust = lib.mapAttrs (
      system: platform:
      if platform.isLinux then
        (lib.systems.elaborate (
          lib.systems.parse.tripleFromSystem (lib.systems.parse.mkMuslSystem platform.parsed)
        )).rust.cargoShortTarget
      else
        rustGnu.${system}
    ) platforms;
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
      artifact ? "${baseNameOf path}-{ver}.jar",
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
        kind = "xml";
        url = "${mavenBase}/${path}/maven-metadata.xml";
        versionQuery = ".metadata.versioning.release";
        assetUrl = "${mavenBase}/${path}/{ver}/${artifact}";
      };
    };
  mavenJars = {
    checker-qual = mavenJar {
      path = "org/checkerframework/checker-qual";
      license = "mit";
      homepage = "https://checkerframework.org/";
      description = "Checker Framework type qualifier annotations";
    };
    dataflow-errorprone = mavenJar {
      path = "io/github/eisop/dataflow-errorprone";
      license = "gpl2Plus";
      homepage = "https://github.com/eisop/checker-framework";
      description = "EISOP Checker Framework dataflow analysis for Error Prone";
    };
    dataflow-nullaway = mavenJar {
      path = "org/checkerframework/dataflow-nullaway";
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
      license = "asl20";
      homepage = "https://jspecify.dev/";
      description = "JSpecify standard Java nullness annotations";
    };
    nullaway = mavenJar {
      path = "com/uber/nullaway/nullaway";
      license = "mit";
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
          license ? [ "mit" ],
        }:
        {
          inherit description license;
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
          license = [
            "mit"
            "asl20"
          ];
        };
      };

  # --- [PNPM] ---------------------------------------------------------------------------

  pnpm = {
    bundle = { };
    license = "mit";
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

  # --- [RELEASES] -----------------------------------------------------------------------

  packageDefs =
    astral
    // mavenJars
    // {
      app-store-connect = {
        raw = true;
        mainProgram = "asc";
        license = "mit";
        description = "App Store Connect CLI for managing releases, TestFlight, metadata, and signing";
        source = {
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
          verifyAssets = true;
          assetUrl = "https://awscli.amazonaws.com/AWSCLIV2-{ver}.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      bambu = {
        versionCheckArg = "version";
        license = "mit";
        description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
        source = {
          repo = "voska/bambu";
          asset = "bambu_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      blender-daily-linux = {
        bundle = { };
        mainProgram = "blender";
        # Blender prints its alpha version and commit on separate lines.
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
          repo = "vadimcn/codelldb";
          asset = "codelldb-{plat}.vsix";
          platforms = targets.node;
        };
      };
      curl-impersonate = {
        mainProgram = null;
        license = "mit";
        description = "curl build that sends browser TLS and HTTP/2 fingerprints";
        source = {
          repo = "lexiforest/curl-impersonate";
          unpack = true;
          stripRoot = false;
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
          repo = "googlefonts/diffenator3";
          unpack = true;
          asset = "diffenator3-{ver}-{plat}.tar.gz";
          platforms = removeAttrs targets.rustGnu [ "aarch64-linux" ];
        };
      };
      dncdbg = {
        license = "mit";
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
      doctl = {
        versionCheckArg = "version";
        completion = "completion {shell}";
        license = "asl20";
        description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
        source = {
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
          repo = "fonttools/fontspector";
          tagPrefix = "fontspector-v";
          unpack = true;
          asset = "fontspector-{ver}-{plat}.tar.gz";
          platforms = removeAttrs targets.rustGnu [ "aarch64-linux" ];
        };
      };
      gam = {
        bundle = { };
        versionCheckArg = "version";
        license = "asl20";
        description = "Google Workspace administration command-line client";
        source = {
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
        description = "Generate images, videos and marketing assets on a Higgsfield plan";
        source = {
          repo = "higgsfield-ai/cli";
          asset = "hf_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      hk = {
        license = "mit";
        description = "Git hook and project lint manager";
        homepage = "https://hk.jdx.dev/";
        source = {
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
          repo = "hostinger/api-cli";
          asset = "hostinger-{ver}-{plat}.tar.gz";
          platforms = targets.goDash;
        };
      };
      ifcconvert = {
        bundle = { };
        mainProgram = "IfcConvert";
        license = "lgpl3Plus";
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
        license = "mit";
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
      macmon = {
        license = "mit";
        description = "Apple Silicon CPU, GPU, ANE, power, disk, network, and battery monitor without sudo";
        source = {
          repo = "vladkens/macmon";
          unpack = true;
          stripRoot = false;
          asset = "macmon-v{ver}-{plat}.tar.gz";
          platforms = { inherit (targets.rust) aarch64-darwin; };
        };
      };
      metal-analyzer = {
        license = "mit";
        description = "Static analyzer for Metal shaders";
        source = {
          repo = "computer-graphics-tools/metal-analyzer";
          tagPrefix = "";
          asset = "metal-analyzer-{plat}.tar.gz";
          platforms = { inherit (targets.rust) aarch64-darwin; };
        };
      };
      mq = {
        raw = true;
        completion = "completion {shell}";
        license = "mit";
        description = "jq-style queries and edits over Markdown structure";
        homepage = "https://mqlang.org/";
        source = {
          repo = "harehare/mq";
          asset = "mq-{plat}";
          platforms = targets.rust;
        };
      };
      nx-cache-server = {
        raw = true;
        mainProgram = "nx-cache-aws";
        versionCheck = false;
        license = "asl20";
        description = "Nx remote cache server over S3-compatible object storage";
        source = {
          repo = "nxcite/nx-cache-server";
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
          repo = "Parallels/pdfm-mcp";
          asset = "pdfm-mcp_{ver}_{plat}.tar.gz";
          platforms.aarch64-darwin = "darwin_universal";
        };
      };
      pkl = {
        raw = true;
        license = "asl20";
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
        # Nx 24 canary reads the v9 lockfile that pnpm 12 writes.
        source = pnpm.source // {
          tagRegex = "^v12\\.";
        };
      };
      powershell = {
        mainProgram = "pwsh";
        license = "mit";
        description = "Cross-platform shell and scripting language based on .NET, bundled with M365 modules";
        homepage = "https://microsoft.com/PowerShell";
        modules = lib.mapAttrs (_: pin: pins.${pin}) psModules;
        source = {
          repo = "PowerShell/PowerShell";
          tagRegex = "^v[0-9.]+(-[a-z]+\\.[0-9]+)?$";
          semverSort = true;
          asset = "powershell-{ver}-{plat}.tar.gz";
          platforms = targets.dotnet;
        };
      };
      pulumi = {
        mainProgram = "pulumi";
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
        license = "asl20";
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
        versionCheck = false;
        license = "mit";
        description = "Cloud storage, object store and SFTP transfers from the rclone beta channel";
        homepage = "https://rclone.org/downloads/#beta";
        source = {
          kind = "webpage";
          url = "https://beta.rclone.org/";
          regex = ''href="\./v([0-9]+\.[0-9]+\.[0-9]+-beta\.[0-9]+\.[a-f0-9]+)/"'';
          semverSort = true;
          verifyAssets = true;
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
          tagRegex = "^v[0-9]+(\\.[0-9]+){3}$";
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
        source =
          let
            base = "https://releases.rive.app/cli/";
          in
          {
            kind = "json-release";
            url = "${base}latest/manifest.json";
            assetUrl = base;
            platforms = removeAttrs targets.node [ "aarch64-linux" ];
          };
      };
      ryl = {
        license = "mit";
        description = "Fast YAML linter";
        source = {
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
        license = "mit";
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
        license = "mit";
        description = "Swift interface, type metadata, and Objective-C declarations of a Mach-O file or dyld shared cache";
        source = {
          repo = "MxIris-Reverse-Engineering/MachOSwiftSection";
          tagPrefix = "";
          asset = "swift-section-{plat}.zip";
          platforms.aarch64-darwin = "macos-universal";
        };
      };
      tombi = {
        bin.tombi = "tombi-cli-*/tombi";
        description = "TOML formatter, linter and language server";
        license = "mit";
        completion = "completion {shell}";
        source = {
          repo = "tombi-toml/tombi";
          asset = "tombi-cli-{ver}-{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      tscli = {
        license = "mit";
        description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
        source = {
          repo = "jaxxstorm/tscli";
          asset = "tscli_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      utiluti = {
        license = "asl20";
        description = "Native macOS file and URL application associations";
        source = {
          repo = "scriptingosx/utiluti";
          asset = "utiluti-{ver}.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      verapdf = {
        sourceProvenance = [ "binaryBytecode" ];
        versionCheck = false;
        license = "mpl20";
        description = "PDF conformance inspection with veraPDF on Temurin";
        homepage = "https://verapdf.org/";
        source = {
          kind = "xml";
          url = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/maven-metadata.xml";
          versionQuery = ".metadata.versioning.latest";
          regex = "^([0-9]+\\.[0-9]+\\.[0-9]+)$";
          assetUrl = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/{ver}/cli-{ver}.jar";
        };
      };
      vl-convert = {
        license = "bsd3";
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
        license = "mit";
        description = "Color raster image to SVG path tracing";
        source = {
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
          repo = "XcodesOrg/xcodes";
          tagPrefix = "";
          asset = "xcodes.zip";
          platforms.aarch64-darwin = "";
        };
      };
      yak = {
        versionCheckArg = "version";
        license = "unfree";
        description = "Rhino package manager CLI";
        homepage = "https://developer.rhino3d.com/guides/yak/";
        source = {
          kind = "xml";
          url = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=yak/tools/&delimiter=/";
          versionQuery = ".ListBucketResult.CommonPrefixes[].Prefix";
          regex = "^yak/tools/([0-9]+\\.[0-9]+\\.[0-9]+)/$";
          semverSort = true;
          verifyAssets = true;
          assetUrl = "https://files.mcneel.com/yak/tools/{ver}/{plat}";
          platforms = lib.mapAttrs (
            system: platform: "${platform}/yak.${if platforms.${system}.isDarwin then "zip" else "tar.gz"}"
          ) targets.dotnet;
        };
      };
    };

  # --- [DOTNET_TOOLS] -------------------------------------------------------------------

  dotnetTools = {
    binlog-mcp.nugetName = "Microsoft.AITools.BinlogMcp";
    roslyn-codelens-mcp.nugetName = "RoslynCodeLens.Mcp";
    ilspycmd = {
      nugetName = "ilspycmd.any";
      envOnly = true;
      # The pinned tool is a standalone net10.0 application.
      runtimeOnly = true;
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
      (nugetName: {
        inherit nugetName;
        envOnly = true;
      });

  # --- [EXTENSION_SOURCES] --------------------------------------------------------------

  extensionSources = {
    # Apple publishes the Pkl extension on GitHub alone, outside the Marketplace and Open VSX
    pkl-vscode = {
      repo = "apple/pkl-vscode";
      tagPrefix = "";
      asset = "pkl-vscode-{ver}.vsix";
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
    unreal-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp311-cp311-macosx_15_0_universal2.whl";
    };
    # Official Node build container jobs run from the runner's externals, which a /nix/store link cannot reach
    github-runner-node24 = {
      kind = "node-index";
      url = "https://nodejs.org/dist/index.json";
      major = 24;
      unpack = true;
      assetUrl = "https://nodejs.org/dist/v{ver}/node-v{ver}-{plat}.tar.xz";
      platforms = removeAttrs targets.node [ "aarch64-darwin" ];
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

  # --- [SOURCES] ----------------------------------------------------------------------

  sources = lib.mapAttrs (_: source: { kind = "github"; } // source) (
    lib.mapAttrs (_: def: def.source) packageDefs
    // lib.mapAttrs' (
      id: pin:
      lib.nameValuePair pin {
        kind = "xml";
        url = "https://www.powershellgallery.com/api/v2/Packages()?$filter=Id%20eq%20%27${id}%27%20and%20IsAbsoluteLatestVersion";
        versionQuery = ".feed.entry.properties.Version";
        assetUrl = "https://www.powershellgallery.com/api/v2/package/${id}/{ver}";
      }
    ) psModules
    // extensionSources
    // lib.mapAttrs (_: tool: {
      kind = "nuget";
      id = lib.toLower tool.nugetName;
    }) dotnetTools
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
    // lib.optionalAttrs (def.source ? repo) { homepage = "https://github.com/${def.source.repo}"; }
    // pins.${name}
    // def
    // {
      source = sources.${name};
    }
  ) packageDefs;

  tools.dotnet = lib.mapAttrs (name: tool: tool // pins.${name}) dotnetTools;
}
