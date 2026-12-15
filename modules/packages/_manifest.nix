{ lib, systems }:
let
  pins = lib.importJSON ./pins.json;

  # --- [TARGETS] ------------------------------------------------------------------------

  platforms = lib.genAttrs systems lib.systems.elaborate;
  targets = rec {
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

  # --- [POWERSHELL_MODULES] -------------------------------------------------------------

  psModules = {
    ExchangeOnlineManagement = "exchange-online-management";
    MicrosoftTeams = "microsoft-teams-module";
    Pester = "pester";
    "PnP.PowerShell" = "pnp-powershell";
    PSScriptAnalyzer = "psscriptanalyzer";
  };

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
        kind = "index";
        url = "${mavenBase}/${path}/maven-metadata.xml";
        regex = "<release>([^<]+)</release>";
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
      awscli2 = {
        mainProgram = "aws";
        description = "AWS Command Line Interface v2, the official bundled installer build";
        homepage = "https://aws.amazon.com/cli/";
        source = {
          kind = "index";
          url = "https://raw.githubusercontent.com/aws/aws-cli/v2/CHANGELOG.rst";
          regex = "\n(2\\.[0-9]+\\.[0-9]+)\n=";
          verifyAssets = true;
          assetUrl = "https://awscli.amazonaws.com/AWSCLIV2-{ver}.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      bambu = {
        versionCheckArg = "version";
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
        # Blender prints its alpha version and commit on separate lines
        versionCheck = false;
        description = "Blender daily alpha release for headless Linux CI";
        homepage = "https://builder.blender.org/";
        # A daily build moves to the archive once its platform's next build lands
        mirrors =
          url:
          lib.unique [
            url
            "${lib.removeSuffix "/archive" (dirOf url)}/archive/${baseNameOf url}"
          ];
        source = {
          kind = "blender-daily";
          feeds = map (path: "https://builder.blender.org/download/daily/${path}?format=json&v=1") [
            ""
            "archive/"
          ];
          platforms.x86_64-linux = "linux";
          # Commits count once every platform Blender runs on here holds a build
          builds = {
            darwin = [
              "arm64"
              "dmg"
            ];
            linux = [
              "x86_64"
              "xz"
            ];
            windows = [
              "amd64"
              "zip"
            ];
          };
          unpack = true;
          followPointer = true;
        };
      };
      blender-ext = {
        raw = true;
        mainProgram = "blender_ext.py";
        versionCheck = false;
        sourceProvenance = [ "fromSource" ];
        description = "Blender extensions CLI helper script";
        source = {
          kind = "git";
          url = "https://github.com/blender/blender.git";
          ref = "refs/tags/v*";
          regex = "refs/tags/v([0-9]+\\.[0-9]+\\.[0-9]+)$";
          semverSort = true;
          assetUrl = "https://raw.githubusercontent.com/blender/blender/v{ver}/scripts/addons_core/bl_pkg/cli/blender_ext.py";
        };
      };
      bottom = {
        # Nightly tags start with a commit hash, which parseDrvName otherwise splits into the name
        version = "0-nightly-${pins.bottom.version}";
        mainProgram = "btm";
        versionCheck = false;
        description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
        source = {
          repo = "ClementTsang/bottom";
          tagPrefix = "nightly-";
          followPointer = true;
          asset = "bottom_{plat}.tar.gz";
          platforms = targets.rust;
        };
      };
      carapace = {
        description = "Multi-shell multi-command argument completer";
        homepage = "https://carapace.sh/";
        source = {
          repo = "carapace-sh/carapace-bin";
          asset = "carapace-bin_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      cargo-dylint = {
        versionCheckArg = [
          "dylint"
          "--version"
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
        description = "MCP server and CLI for Chrome DevTools";
        homepage = "https://github.com/ChromeDevTools/chrome-devtools-mcp";
        source = {
          kind = "index";
          url = "https://registry.npmjs.org/-/package/chrome-devtools-mcp/dist-tags";
          regex = ''"latest":"([^"]+)"'';
          assetUrl = "https://registry.npmjs.org/chrome-devtools-mcp/-/chrome-devtools-mcp-{ver}.tgz";
        };
      };
      codelldb = {
        versionCheck = false;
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
        versionCheckArg = "version";
        description = "Docker CLI plugin for extended build capabilities with BuildKit";
        source = {
          repo = "docker/buildx";
          asset = "buildx-v{ver}.{plat}";
          platforms = targets.goDash;
        };
      };
      doctl = {
        versionCheckArg = "version";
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
          kind = "index";
          url = "https://marketplace.visualstudio.com/items?itemName=adobe.extendscript-debug";
          regex = "\"version\":\"([0-9]+\\.[0-9]+\\.[0-9]+)\"";
          semverSort = true;
          assetUrl = "https://adobe.gallery.vsassets.io/_apis/public/gallery/publisher/adobe/extension/extendscript-debug/{ver}/assetbyname/Microsoft.VisualStudio.Services.VSIXPackage";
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
        versionCheckArg = "version";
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
        description = "Generate images, videos and marketing assets on a Higgsfield plan";
        source = {
          repo = "higgsfield-ai/cli";
          asset = "hf_{ver}_{plat}.tar.gz";
          platforms = targets.go;
        };
      };
      hostinger = {
        versionCheckArg = "version";
        completion = "completion {shell}";
        man = [ "manpages/*.1" ];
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
          platforms = targets.rust;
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
      oxfmt = {
        bin.oxfmt = "oxfmt-*";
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
        # Projects and recipe lockfiles naming pnpm 12 resolve this release line while `pnpm` follows prereleases
        source = pnpm.source // {
          tagRegex = "^v12\\.";
        };
      };
      powershell = {
        mainProgram = "pwsh";
        description = "Cross-platform shell and scripting language based on .NET, bundled with PowerShell Gallery modules";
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
        versionCheck = false;
        description = "Cloud storage, object store and SFTP transfers from the rclone beta channel";
        homepage = "https://rclone.org/downloads/#beta";
        source = {
          kind = "index";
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
        description = "Rhino C++ SDK with matching Mac framework stubs";
        homepage = "https://developer.rhino3d.com/guides/cpp/installing-tools-mac/";
        source = {
          kind = "rhino-sdk";
          inherit (rhinoDaily) url cadence regex;
          index = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=dujour/exe/{month}/rh{series}sdk_";
          download = "https://files.mcneel.com/";
          platforms = [ "aarch64-darwin" ];
        };
      };
      rhino-sdk-dotnet = {
        mainProgram = null;
        sourceProvenance = [ "binaryBytecode" ];
        description = "NuGet packages of the RhinoCommon, Grasshopper, and Grasshopper 2 assemblies in the Rhino daily";
        homepage = "https://developer.rhino3d.com/guides/rhinocommon/";
        source = {
          kind = "rhino-sdk";
          inherit (rhinoDaily) url cadence regex;
          index = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=dujour/exe/{day}/rhino_{line}.";
          download = "https://files.mcneel.com/";
          platforms = [
            "aarch64-darwin"
            "aarch64-linux"
            "x86_64-linux"
          ];
        };
      };
      rive-cli = {
        mainProgram = "rive";
        description = "Rive scene build, verify, and capture command line";
        homepage = "https://rive.app/";
        source = {
          kind = "index";
          url = "https://releases.rive.app/cli/latest/manifest.json";
          regex = ''"version":\s*"([^"]+)"'';
          assetUrl = "https://releases.rive.app/cli/v{ver}/rive-{plat}.tar.gz";
          platforms = {
            aarch64-darwin = "macos-arm64";
            x86_64-linux = "linux-x64";
          };
        };
      };
      ryl = {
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
        mainProgram = null;
        description = "Swift ${swiftBranch} development snapshot toolchain that xcrun and xcodebuild select by bundle identifier";
        homepage = "https://www.swift.org/install/macos/";
        source = swiftSnapshot // {
          assetUrl = "https://download.swift.org/swift-${swiftBranch}-branch/xcode/swift-{ver}/swift-{ver}-osx.pkg";
          platforms.aarch64-darwin = "";
        };
      };
      traefik = {
        versionCheckArg = "version";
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
        versionCheck = false;
        description = "PDF conformance inspection with veraPDF on Temurin";
        homepage = "https://verapdf.org/";
        source = {
          kind = "index";
          url = "https://artifactory.openpreservation.org/artifactory/vera-dev/org/verapdf/apps/cli/maven-metadata.xml";
          regex = "<latest>([0-9]+\\.[0-9]+\\.[0-9]+)</latest>";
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
        versionCheck = false;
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
        description = "Rhino package manager CLI";
        homepage = "https://developer.rhino3d.com/guides/yak/";
        source = {
          kind = "index";
          url = "https://s3.amazonaws.com/files.na.mcneel.com/?list-type=2&prefix=yak/tools/&delimiter=/";
          regex = "<Prefix>yak/tools/([0-9]+\\.[0-9]+\\.[0-9]+)/</Prefix>";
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
    binlog-mcp.nugetName = "Microsoft.AITools.BinlogMcp";
    roslyn-codelens-mcp.nugetName = "RoslynCodeLens.Mcp";
    ilspycmd = {
      nugetName = "ilspycmd.any";
      envOnly = true;
      # ilspycmd ships as a standalone net10.0 application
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
        runtimeOnly = true;
      });

  # --- [DOTNET_SDK] ---------------------------------------------------------------------

  # Daily pointer of the pinned major names its newest feature band build, since the feed CDN serves one cached listing for every query
  dotnetSdk = {
    kind = "index";
    url = "https://aka.ms/dotnet/${lib.versions.major pins.dotnet-sdk.version}.0/daily/productCommit-${targets.dotnet.aarch64-darwin}.json";
    regex = ''"sdk": \{[^}]*"version": "([^"]+)"'';
    followPointer = true;
    verifyAssets = true;
    assetUrl = "https://ci.dot.net/public/Sdk/{ver}/dotnet-sdk-{ver}-{plat}.tar.gz";
    platforms = targets.dotnet;
  };

  # --- [RHINO] --------------------------------------------------------------------------

  rhinoDaily = {
    kind = "index";
    url = "https://files.mcneel.com/rhino/9/mac/updates/commercialBleedingEdgeUpdates.xml";
    regex = ''sparkle:version="([0-9.]+)"'';
    cadence = "nightly";
    assetUrl = "https://files.mcneel.com/dujour/dmg/rhino_{ver}.dmg";
  };

  # McNeel publishes its Xcode settings separately from the daily SDK.
  rhinoProject = {
    kind = "git";
    url = "https://github.com/mcneel/rhino_sdk_cpp.git";
    ref = "refs/tags/v*";
    regex = "refs/tags/v([0-9]+(?:\\.[0-9]+){3})$";
    semverSort = true;
    unpack = true;
    assetUrl = "https://github.com/mcneel/rhino_sdk_cpp/archive/refs/tags/v{ver}.tar.gz";
  };

  # --- [EXTENSION_SOURCES] --------------------------------------------------------------

  extensionSources = {
    # Apple publishes the Pkl extension on GitHub alone, outside the Marketplace and Open VSX
    pkl-vscode = {
      repo = "apple/pkl-vscode";
      tagPrefix = "";
      asset = "pkl-vscode-{ver}.vsix";
    };
    # The Pkl extension falls back to its bundled server or downloads newer ones under ~/.pkl, where no setting moves them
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
    unreal-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp311-cp311-macosx_15_0_universal2.whl";
    };
    # Official Node build container jobs run from the runner's externals, which a /nix/store link cannot reach
    github-runner-node24 = {
      kind = "index";
      url = "https://nodejs.org/dist/index.json";
      regex = ''"version":"v(24\.[0-9]+\.[0-9]+)"'';
      semverSort = true;
      verifyAssets = true;
      unpack = true;
      assetUrl = "https://nodejs.org/dist/v{ver}/node-v{ver}-{plat}.tar.xz";
      platforms = removeAttrs targets.node [ "aarch64-darwin" ];
    };
  };

  # --- [GRAMMAR_SOURCES] ----------------------------------------------------------------

  # Released grammar tarballs carry generated parsers ahead of nixpkgs grammars
  grammarSources = lib.genAttrs' [ "c-sharp" ] (
    language:
    lib.nameValuePair "tree-sitter-${language}" {
      repo = "tree-sitter/tree-sitter-${language}";
      asset = "tree-sitter-${language}.tar.gz";
      unpack = true;
      stripRoot = false;
    }
  );

  # --- [GUEST_SOURCES] ------------------------------------------------------------------

  # Windows guest installers staged by the VM apply
  guestSources = {
    win11debloat = {
      repo = "Raphire/Win11Debloat";
      tagPrefix = "";
      asset = "Win11Debloat.zip";
    };
    # Scoop publishes its installer on the default branch alone, so the pin follows the branch head
    scoop-installer = {
      kind = "git";
      url = "https://github.com/ScoopInstaller/Install.git";
      ref = "refs/heads/master";
      regex = "^([0-9a-f]{40})\t";
      followPointer = true;
      assetUrl = "https://raw.githubusercontent.com/ScoopInstaller/Install/{ver}/install.ps1";
    };
  };

  # --- [MODEL_SOURCES] ------------------------------------------------------------------

  # Hugging Face model repositories whisper-cpp loads from share/whisper
  modelSources = {
    # The turbo quantization keeps one file name across revisions, so the pin follows the repository head
    whisper-large-v3-turbo = {
      kind = "index";
      url = "https://huggingface.co/api/models/ggerganov/whisper.cpp";
      regex = ''"sha":"([0-9a-f]{40})"'';
      followPointer = true;
      assetUrl = "https://huggingface.co/ggerganov/whisper.cpp/resolve/{ver}/ggml-large-v3-turbo-q5_0.bin";
    };
    # Silero releases add a versioned file beside earlier ones
    whisper-vad = {
      kind = "index";
      url = "https://huggingface.co/api/models/ggml-org/whisper-vad";
      regex = ''"rfilename":"ggml-silero-v([0-9.]+)\.bin"'';
      semverSort = true;
      assetUrl = "https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v{ver}.bin";
    };
  };

  # --- [SWIFT_SNAPSHOT] -----------------------------------------------------------------

  # Nightly snapshot of one Swift branch, read once for the toolchain installer and the host library sources it rebuilds
  swiftBranch = "6.5.x";
  swiftSnapshot = {
    kind = "index";
    cadence = "nightly";
    url = "https://www.swift.org/api/v1/install/dev/${swiftBranch}/macos.json";
    regex = ''"dir":"swift-(${lib.escapeRegex swiftBranch}-DEVELOPMENT-SNAPSHOT-[0-9-]+-[a-z])"'';
  };
  # Host library sources at the snapshot's tag, one asset per file, keyed by module folder and file name
  swiftHostSources = swiftSnapshot // {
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

  # --- [SOURCES] ------------------------------------------------------------------------

  nugetSource = id: {
    kind = "index";
    url = "https://api.nuget.org/v3-flatcontainer/${id}/index.json";
    regex = ''"([0-9][^"]*)"'';
    semverSort = true;
    assetUrl = "https://api.nuget.org/v3-flatcontainer/${id}/{ver}/${id}.{ver}.nupkg";
  };
  sources = lib.mapAttrs (_: source: { kind = "github"; } // source) (
    lib.mapAttrs (_: def: def.source) packageDefs
    // lib.mapAttrs' (
      id: pin:
      lib.nameValuePair pin {
        kind = "index";
        url = "https://www.powershellgallery.com/api/v2/Packages()?$filter=Id%20eq%20%27${id}%27%20and%20IsAbsoluteLatestVersion";
        regex = "<d:Version>([^<]+)</d:Version>";
        assetUrl = "https://www.powershellgallery.com/api/v2/package/${id}/{ver}";
      }
    ) psModules
    // extensionSources
    // grammarSources
    // guestSources
    // modelSources
    // {
      dotnet-sdk = dotnetSdk;
      # Repository scripts match Ok and Error as classes, which the nixpkgs release declares as functions
      expression = {
        kind = "pypi";
        pkg = "expression";
        wheel = "py3-none-any.whl";
      };
      rhino-mac = rhinoDaily;
      rhino-xcode = rhinoProject;
      swift-host-sources = swiftHostSources;
    }
    // lib.genAttrs [
      "grasshopper"
      "grasshopper2"
      "rhinocommon"
    ] nugetSource
    // lib.mapAttrs (_: tool: nugetSource (lib.toLower tool.nugetName)) dotnetTools
  );
  # Media, typography, and workstation recipes scoped to Darwin workstations
  darwinOnlyPackages = [
    "aio-cli"
    "auto-editor"
    "fontheight-cli"
    "fonttools"
    "gallery-dl"
    "harfbuzz"
    "hops"
    "mermaid-cli"
    "npm-tools-workstation"
    "ocrmypdf"
    "swiftlint"
    "tesseract"
    "yt-dlp"
  ];
in

# --- [MANIFEST] -------------------------------------------------------------------------

{
  inherit darwinOnlyPackages pins sources;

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
