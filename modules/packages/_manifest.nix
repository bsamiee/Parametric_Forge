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
    go = {
      aarch64-darwin = "darwin_arm64";
      x86_64-linux = "linux_amd64";
      aarch64-linux = "linux_arm64";
    };
    goDash = lib.mapAttrs (_: lib.replaceStrings [ "_" ] [ "-" ]) go;
    osx = goDash // {
      aarch64-darwin = "osx-arm64";
    };
  };

  # --- [POWERSHELL_MODULES] -------------------------------------------------------------

  psModules = {
    ExchangeOnlineManagement = "exchange-online-management";
    MicrosoftTeams = "microsoft-teams-module";
    "PnP.PowerShell" = "pnp-powershell";
  };

  # --- [RELEASES] -----------------------------------------------------------------------

  packageDefs = {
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
      license = "mit";
      description = "Bambu Lab printer command-line client over LAN for slicing, preflight, print control, and monitoring";
      source = {
        kind = "github";
        repo = "voska/bambu";
        asset = "bambu_{ver}_{plat}.tar.gz";
        platforms = targets.go;
      };
    };
    bottom = {
      # Nightly tags start with a commit hash, which parseDrvName otherwise splits into the name
      version = "0-nightly-${pins.bottom.version}";
      mainProgram = "btm";
      license = "mit";
      description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
      source = {
        kind = "github";
        repo = "ClementTsang/bottom";
        tagPrefix = "nightly-";
        asset = "bottom_{plat}.tar.gz";
        platforms = targets.rust;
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
    curl-impersonate = {
      stripRoot = false;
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
    doctl = {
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
    gam = {
      bundle = { };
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
    hostinger = {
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
    nx-cache-server = {
      raw = true;
      mainProgram = "nx-cache-aws";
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
        platforms = {
          aarch64-darwin = "osx-arm64";
          x86_64-linux = "linux-x64";
          aarch64-linux = "linux-arm64";
        };
      };
    };
    rclone = {
      completion = "completion {shell} -";
      man = [ "rclone.1" ];
      license = "mit";
      description = "rclone beta build of each master commit: cloud, object-store, and SFTP remotes";
      homepage = "https://rclone.org/downloads/#beta";
      source = {
        kind = "webpage";
        url = "https://beta.rclone.org/version.txt";
        regex = "rclone v(\\S+)";
        unpack = true;
        assetUrl = "https://beta.rclone.org/v{ver}/rclone-v{ver}-{plat}.zip";
        platforms = targets.osx;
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
  };

  # --- [NPM_TOOLS] ----------------------------------------------------------------------

  npmToolDefs = {
    "@adobe/aio-cli" = {
      pin = "aio-cli";
      commands = [ "aio" ];
      env = {
        AIO_TELEMETRY_DISABLED = "1";
        AIO_SKIP_NEW_VERSION_CHECK = "1";
      };
    };
    "@aredotna/cli" = {
      pin = "aredotna-cli";
      commands = [ "arena" ];
    };
    "@electron/asar" = {
      pin = "electron-asar";
      commands = [ "asar" ];
    };
    "@gltf-transform/cli" = {
      pin = "gltf-transform-cli";
      commands = [ "gltf-transform" ];
      tags = [
        "latest"
        "next"
      ];
    };
    "@modelcontextprotocol/inspector" = {
      pin = "mcp-inspector";
      headless = true;
      commands = [
        "mcp-inspector"
        "mcpdo"
      ];
    };
    "@mermaid-js/mermaid-cli" = {
      pin = "mermaid-cli";
      commands = [ "mmdc" ];
    };
    "@nexrender/cli" = {
      pin = "nexrender-cli";
      commands = [ "nexrender-cli" ];
    };
    "@n8n/cli" = {
      pin = "n8n-cli";
      headless = true;
      commands = [ "n8n-cli" ];
      tags = [
        "latest"
        "beta"
      ];
    };
    "@pnp/cli-microsoft365" = {
      pin = "m365-cli";
      headless = true;
      commands = [ "m365" ];
      tags = [
        "latest"
        "next"
      ];
      env.CLIMICROSOFT365_NOUPDATE = "1";
    };
    "@slidev/cli" = {
      pin = "slidev-cli";
      headless = true;
      commands = [ "slidev" ];
    };
    "@tavily/cli" = {
      pin = "tavily-cli";
      headless = true;
      commands = [ "tvly" ];
    };
    awwwards-mcp = {
      headless = true;
      commands = [
        "awwwards-mcp"
        "awwwards-index"
        "awwwards-verify"
        "awwwards-build-project"
      ];
    };
    bambu-printer-mcp.env.BAMBU_MODEL = "h2d";
    cf = {
      pin = "cloudflare-cf";
      headless = true;
      env.CF_SEND_TELEMETRY = "false";
    };
    ctx7 = {
      headless = true;
      env.CTX7_TELEMETRY_DISABLED = "1";
    };
    defuddle.headless = true;
    hyperframes.env = {
      HYPERFRAMES_NO_TELEMETRY = "1";
      HYPERFRAMES_NO_UPDATE_CHECK = "1";
    };
    # VS Code's oxfmt --lsp integration resolves the npm package, not the release binary
    oxfmt = {
      pin = "oxfmt-npm";
      headless = true;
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
  };

  # --- [UV_TOOLS] -----------------------------------------------------------------------

  uvToolDefs = {
    afdko = {
      # Newest CPython the release publishes wheels for, so no compiler builds it during activation
      python = "3.13";
      commands = [
        "spot"
        "tx"
        "otfautohint"
        "makeotf"
        "ttxn"
        "sfntdiff"
      ];
    };
    fontmake = {
      python = "3.14";
      extras = [ "pathops" ];
    };
    foundrytools-cli = {
      python = "3.14";
      commands = [ "ftcli" ];
    };
    glyphsLib = {
      pin = "glyphslib";
      commands = [
        "glyphs2ufo"
        "ufo2glyphs"
      ];
    };
    hyperglot.commands = [
      "hyperglot"
      "hyperglot-data"
      "hyperglot-report"
    ];
    nanoemoji.python = "3.14";
    youseedee = { };
    notebooklm-py = {
      extras = [
        "browser"
        "cookies"
        "headless"
      ];
      commands = [ "notebooklm" ];
    };
    opentimelineio = {
      python = "3.13";
      withPins = [
        "otio-fcp-adapter"
        "otio-fcpx-xml-adapter"
        "otio-aaf-adapter"
      ];
      commands = [
        "otiotool"
        "otioconvert"
        "otiocat"
        "otiostat"
        "otiopluginfo"
      ];
    };
    py-aep.commands = [
      "aep-inspect"
      "aep-compare"
      "aep-validate"
      "aep-visualize"
    ];
    ifcquery = {
      withPins = [ "ifctester" ];
      launchers.ifctester = "python -I -m ifctester";
    };
    blender-asset-tracer = {
      commands = [ ];
      launchers.blender-asset-tracer = "bat";
    };
    blender-mcp = {
      git = "https://projects.blender.org/lab/blender_mcp.git";
      subdirectory = "mcp";
    };
    mcp-for-blender = { };
    mcp-proxy-for-aws-cli = {
      headless = true;
      python = "3.14";
    };
    psd-tools = { };
    psd2svg = { };
    pymobiledevice3 = { };
    trafilatura.headless = true;
  };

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
  };

  # --- [PINS] ---------------------------------------------------------------------------

  pinOf = name: def: def.pin or name;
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
      pkg: def:
      lib.nameValuePair (pinOf pkg def) (
        {
          kind = "npm";
          inherit pkg;
        }
        // lib.optionalAttrs (def ? tags) { inherit (def) tags; }
      )
    ) npmToolDefs
    // lib.mapAttrs' (
      name: def:
      lib.nameValuePair def.pin {
        kind = "nuget";
        id = lib.toLower name;
      }
    ) dotnetToolDefs
    // lib.mapAttrs' (
      pkg: def:
      lib.nameValuePair (pinOf pkg def) (
        if def ? git then
          {
            kind = "git";
            url = def.git;
          }
        else
          {
            kind = "pypi";
            inherit pkg;
          }
      )
    ) uvToolDefs
    // lib.genAttrs (lib.concatMap (def: def.withPins or [ ]) (lib.attrValues uvToolDefs)) (pkg: {
      kind = "pypi";
      inherit pkg;
    });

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
    npm = lib.mapAttrs (
      name: def:
      removeAttrs def [
        "pin"
        "tags"
      ]
      // {
        commands = def.commands or [ name ];
        headless = def.headless or false;
      }
      // pins.${pinOf name def}
    ) npmToolDefs;
    dotnet = lib.mapAttrs (_: def: removeAttrs def [ "pin" ] // pins.${def.pin}) dotnetToolDefs;
    uv = lib.mapAttrs (
      name: def:
      removeAttrs def [
        "pin"
        "withPins"
      ]
      // {
        commands = def.commands or [ name ];
        headless = def.headless or false;
        inherit (pins.${pinOf name def}) version;
      }
      // lib.optionalAttrs (def ? withPins) {
        withPackages = map (pkg: "${pkg}==${pins.${pkg}.version}") def.withPins;
      }
    ) uvToolDefs;
  };
}
