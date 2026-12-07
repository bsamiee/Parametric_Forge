let
  pins = ./pins.json |> builtins.readFile |> builtins.fromJSON;

  psGallery = id: {
    kind = "webpage";
    url = "https://www.powershellgallery.com/api/v2/Packages()?$filter=Id%20eq%20%27${id}%27%20and%20IsAbsoluteLatestVersion";
    regex = "<d:Version>([^<\\s]+)</d:Version>";
    assetUrl = "https://www.powershellgallery.com/api/v2/package/${id}/{ver}";
  };

  assetMeta =
    unpack: stripRoot: a:
    a
    // (if unpack then { fetch = "zip"; } else { })
    // (if stripRoot != null then { inherit stripRoot; } else { });

  psModuleDefs = {
    ExchangeOnlineManagement = {
      pin = "exchange-online-management";
      source = psGallery "ExchangeOnlineManagement";
    };
    MicrosoftTeams = {
      pin = "microsoft-teams-module";
      source = psGallery "MicrosoftTeams";
    };
    "PnP.PowerShell" = {
      pin = "pnp-powershell";
      source = psGallery "PnP.PowerShell";
    };
  };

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
      homepage = "https://github.com/voska/bambu";
      source = {
        kind = "github";
        repo = "voska/bambu";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/voska/bambu/releases/download/v{ver}/bambu_{ver}_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin_arm64";
          x86_64-linux = "linux_amd64";
          aarch64-linux = "linux_arm64";
        };
      };
    };
    bottom = {
      version = "0.15.0-nightly-${pins.bottom.version}";
      mainProgram = "btm";
      license = "mit";
      description = "Cross-platform graphical process and system monitor with Apple Silicon GPU support";
      homepage = "https://github.com/ClementTsang/bottom";
      source = {
        kind = "github";
        repo = "ClementTsang/bottom";
        prerelease = true;
        tagPrefix = "nightly-";
        prefix = "nightly-";
        url = "https://github.com/ClementTsang/bottom/releases/download/nightly-{ver}/bottom_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-musl";
          aarch64-linux = "aarch64-unknown-linux-musl";
        };
      };
    };
    chrome-devtools-mcp = {
      platformIndependent = true;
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
      homepage = "https://github.com/lexiforest/curl-impersonate";
      source = {
        kind = "github";
        repo = "lexiforest/curl-impersonate";
        prerelease = true;
        prefix = "v";
        unpack = true;
        url = "https://github.com/lexiforest/curl-impersonate/releases/download/v{ver}/curl-impersonate-v{ver}.{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "arm64-macos";
          x86_64-linux = "x86_64-linux-musl";
          aarch64-linux = "aarch64-linux-musl";
        };
      };
    };
    diffenator3 = {
      license = "asl20";
      description = "Font version comparison over tables, kerning, glyphs, and rendered words";
      homepage = "https://github.com/googlefonts/diffenator3";
      source = {
        kind = "github";
        repo = "googlefonts/diffenator3";
        prefix = "v";
        unpack = true;
        url = "https://github.com/googlefonts/diffenator3/releases/download/v{ver}/diffenator3-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-gnu";
        };
      };
    };
    doctl = {
      license = "asl20";
      description = "DigitalOcean command-line client for Droplets, DNS, Spaces keys, Kubernetes, Apps, and the account";
      homepage = "https://github.com/digitalocean/doctl";
      source = {
        kind = "github";
        repo = "digitalocean/doctl";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/digitalocean/doctl/releases/download/v{ver}/doctl-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin-arm64";
          x86_64-linux = "linux-amd64";
          aarch64-linux = "linux-arm64";
        };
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
        ];
        cliPlatforms = {
          aarch64-darwin = "osx-arm64";
          x86_64-linux = "linux-amd64";
          aarch64-linux = "linux-arm64";
        };
        extPlatforms = {
          aarch64-darwin = "osx_arm64";
          x86_64-linux = "linux_amd64";
          aarch64-linux = "linux_arm64";
        };
      };
    };
    energyplus = {
      license = "bsd3";
      runtime = {
        root = "opt/energyplus";
        exclude = [
          "ExampleFiles"
          "Documentation"
        ];
        shebangDirs = [ "." ];
        env = {
          roots = [ "ENERGYPLUS_DIR" ];
          paths = { };
        };
        wrappers = {
          energyplus = "energyplus";
          "energyplus-${pins.energyplus.version}" = "energyplus";
          runenergyplus = "runenergyplus";
          runepmacro = "runepmacro";
          runreadvars = "runreadvars";
          EPMacro = "EPMacro";
          ExpandObjects = "ExpandObjects";
          ConvertInputFormat = "ConvertInputFormat";
          "ConvertInputFormat-${pins.energyplus.version}" = "ConvertInputFormat";
        };
      };
      description = "Whole building energy simulation runtime";
      homepage = "https://energyplus.net";
      source = {
        kind = "github";
        repo = "NatLabRockies/EnergyPlus";
        prerelease = true;
        prefix = "v";
        tagRegex = "^v[0-9.]+(-RC[0-9]+)?$";
        assetRegex = true;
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
      homepage = "https://github.com/googlefonts/fontc";
      source = {
        kind = "github";
        repo = "googlefonts/fontc";
        prerelease = true;
        tagPrefix = "fontc-v";
        prefix = "fontc-v";
        url = "https://github.com/googlefonts/fontc/releases/download/fontc-v{ver}/fontc-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-musl";
          aarch64-linux = "aarch64-unknown-linux-musl";
        };
      };
    };
    gam = {
      license = "asl20";
      description = "Google Workspace administration command-line client";
      homepage = "https://github.com/GAM-team/GAM";
      source = {
        kind = "github";
        repo = "GAM-team/GAM";
        prerelease = true;
        prefix = "v";
        assetRegex = true;
        unpack = true;
        platforms = {
          aarch64-darwin = "-macos([0-9.]+)-arm64\\.tar\\.xz$";
          x86_64-linux = "-linux-x86_64-glibc([0-9.]+)\\.tar\\.xz$";
          aarch64-linux = "-linux-arm64-glibc([0-9.]+)\\.tar\\.xz$";
        };
      };
    };
    gemini-api = {
      license = "asl20";
      description = "Gemini Interactions API command-line client for generation, media analysis, files, and managed agents";
      homepage = "https://github.com/google-gemini/gemini-api-cli";
      source = {
        kind = "github";
        repo = "google-gemini/gemini-api-cli";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/google-gemini/gemini-api-cli/releases/download/v{ver}/gemini-api_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "Darwin_arm64";
          x86_64-linux = "Linux_x86_64";
          aarch64-linux = "Linux_arm64";
        };
      };
    };
    higgsfield = {
      license = "mit";
      description = "Higgsfield CLI: image, video, and marketing generation on a Higgsfield plan";
      homepage = "https://github.com/higgsfield-ai/cli";
      source = {
        kind = "github";
        repo = "higgsfield-ai/cli";
        prefix = "v";
        url = "https://github.com/higgsfield-ai/cli/releases/download/v{ver}/hf_{ver}_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin_arm64";
          x86_64-linux = "linux_amd64";
          aarch64-linux = "linux_arm64";
        };
      };
    };
    hostinger = {
      license = "mit";
      description = "Hostinger API command-line client for VPS, DNS, domains, mail, and hosting";
      homepage = "https://github.com/hostinger/api-cli";
      source = {
        kind = "github";
        repo = "hostinger/api-cli";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/hostinger/api-cli/releases/download/v{ver}/hostinger-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin-arm64";
          x86_64-linux = "linux-amd64";
          aarch64-linux = "linux-arm64";
        };
      };
    };
    ifcconvert = {
      stripRoot = false;
      mainProgram = "IfcConvert";
      license = "lgpl3Plus";
      description = "IFC geometry to glTF, OBJ, SVG, and STEP";
      homepage = "https://ifcopenshell.org";
      source = {
        kind = "github";
        repo = "IfcOpenShell/IfcOpenShell";
        prerelease = true;
        tagPrefix = "ifcconvert-";
        prefix = "ifcconvert-";
        unpack = true;
        url = "https://github.com/IfcOpenShell/IfcOpenShell/releases/download/ifcconvert-{ver}/ifcconvert-{ver}-{plat}.zip";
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
      homepage = "https://github.com/vladkens/macmon";
      source = {
        kind = "github";
        repo = "vladkens/macmon";
        prefix = "v";
        unpack = true;
        url = "https://github.com/vladkens/macmon/releases/download/v{ver}/macmon-v{ver}-{plat}.tar.gz";
        platforms.aarch64-darwin = "aarch64-apple-darwin";
      };
    };
    mise = {
      license = "mit";
      description = "Polyglot tool version manager and task runner (prebuilt release)";
      homepage = "https://mise.jdx.dev";
      source = {
        kind = "github";
        repo = "jdx/mise";
        prefix = "v";
        tagRegex = "^v[0-9]+\\.[0-9]+\\.[0-9]+$";
        url = "https://github.com/jdx/mise/releases/download/v{ver}/mise-v{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "macos-arm64";
          x86_64-linux = "linux-x64-musl";
          aarch64-linux = "linux-arm64-musl";
        };
      };
    };
    mq = {
      license = "mit";
      description = "jq-style queries and edits over Markdown structure";
      homepage = "https://mqlang.org/";
      source = {
        kind = "github";
        repo = "harehare/mq";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/harehare/mq/releases/download/v{ver}/mq-{plat}";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-musl";
          aarch64-linux = "aarch64-unknown-linux-musl";
        };
      };
    };
    openstudio = {
      license = "bsd3";
      runtime = {
        root = "opt/openstudio";
        exclude = [
          "Examples"
          "include"
        ];
        shebangDirs = [ "bin" ];
        env = {
          roots = [ ];
          paths.OPENSTUDIO_RADIANCE_ROOT = "Radiance";
        };
        wrappers = {
          openstudio = "bin/openstudio";
          openstudio-install-utility = "bin/install_utility";
        };
      };
      description = "OpenStudio SDK and CLI for whole-building energy modeling";
      homepage = "https://openstudio.net";
      source = {
        kind = "github";
        repo = "NatLabRockies/OpenStudio";
        prerelease = true;
        prefix = "v";
        assetRegex = true;
        unpack = true;
        platforms = {
          aarch64-darwin = "-Darwin-arm64\\.tar\\.gz$";
          x86_64-linux = "-Ubuntu-.*-x86_64\\.tar\\.gz$";
          aarch64-linux = "-Ubuntu-.*-arm64\\.tar\\.gz$";
        };
      };
    };
    otel-desktop-viewer = {
      stripRoot = false;
      license = "asl20";
      description = "OpenTelemetry OTLP receiver with a DuckDB store, query commands, and a browser viewer";
      homepage = "https://github.com/CtrlSpice/otel-desktop-viewer";
      source = {
        kind = "github";
        repo = "CtrlSpice/otel-desktop-viewer";
        prerelease = true;
        prefix = "v";
        unpack = true;
        url = "https://github.com/CtrlSpice/otel-desktop-viewer/releases/download/v{ver}/otel-desktop-viewer_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin_arm64";
          x86_64-linux = "linux_amd64";
          aarch64-linux = "linux_arm64";
        };
      };
    };
    oxfmt = {
      license = "mit";
      description = "Oxc formatter for the JavaScript ecosystem and JSON";
      homepage = "https://oxc.rs/docs/guide/usage/formatter";
      source = {
        kind = "github";
        repo = "oxc-project/oxc";
        prerelease = true;
        tagPrefix = "oxfmt_v";
        prefix = "oxfmt_v";
        url = "https://github.com/oxc-project/oxc/releases/download/oxfmt_v{ver}/oxfmt-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-musl";
          aarch64-linux = "aarch64-unknown-linux-musl";
        };
      };
    };
    pandoc = {
      license = "gpl2Plus";
      description = "Universal document converter";
      homepage = "https://pandoc.org/";
      source = {
        kind = "github";
        repo = "jgm/pandoc";
        prerelease = true;
        unpack = true;
        url = "https://github.com/jgm/pandoc/releases/download/{ver}/pandoc-{ver}-{plat}";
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
      homepage = "https://github.com/Parallels/pdfm-mcp";
      source = {
        kind = "github";
        repo = "Parallels/pdfm-mcp";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/Parallels/pdfm-mcp/releases/download/v{ver}/pdfm-mcp_{ver}_{plat}.tar.gz";
        platforms.aarch64-darwin = "darwin_universal";
      };
    };
    powershell = {
      mainProgram = "pwsh";
      license = "mit";
      description = "Cross-platform shell and scripting language based on .NET, bundled with M365 modules";
      homepage = "https://microsoft.com/PowerShell";
      modules = builtins.mapAttrs (_: m: {
        asset = {
          inherit (pins.${m.pin}) url hash;
        };
        inherit (pins.${m.pin}) version;
      }) psModuleDefs;
      source = {
        kind = "github";
        repo = "PowerShell/PowerShell";
        prerelease = true;
        prefix = "v";
        tagRegex = "^v[0-9.]+(-[a-z]+\\.[0-9]+)?$";
        semverSort = true;
        url = "https://github.com/PowerShell/PowerShell/releases/download/v{ver}/powershell-{ver}-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "osx-arm64";
          x86_64-linux = "linux-x64";
          aarch64-linux = "linux-arm64";
        };
      };
    };
    rclone = {
      license = "mit";
      description = "rclone beta build of each master commit: cloud, object-store, and SFTP remotes";
      homepage = "https://rclone.org/downloads/#beta";
      source = {
        kind = "webpage";
        url = "https://beta.rclone.org/version.txt";
        regex = "rclone v(\\S+)";
        unpack = true;
        assetUrl = "https://beta.rclone.org/v{ver}/rclone-v{ver}-{plat}.zip";
        platforms = {
          aarch64-darwin = "osx-arm64";
          x86_64-linux = "linux-amd64";
          aarch64-linux = "linux-arm64";
        };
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
    scheherazade-new = {
      platformIndependent = true;
      mainProgram = null;
      license = "ofl";
      description = "Font designed in a similar style to traditional Naskh typefaces";
      homepage = "https://software.sil.org/scheherazade/";
      source = {
        kind = "github";
        repo = "silnrsi/font-scheherazade";
        prerelease = true;
        prefix = "v";
        unpack = true;
        url = "https://github.com/silnrsi/font-scheherazade/releases/download/v{ver}/ScheherazadeNew-{ver}.zip";
      };
    };
    single-file-cli = {
      mainProgram = "single-file";
      license = "agpl3Plus";
      description = "Saves a web page with its resources as one HTML file through Chrome";
      homepage = "https://github.com/gildas-lormeau/single-file-cli";
      source = {
        kind = "github";
        repo = "gildas-lormeau/single-file-cli";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/gildas-lormeau/single-file-cli/releases/download/v{ver}/single-file-{plat}";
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
      homepage = "https://github.com/nalgeon/sqlean";
      source = {
        kind = "github";
        repo = "nalgeon/sqlean";
        prerelease = true;
        unpack = true;
        url = "https://github.com/nalgeon/sqlean/releases/download/{ver}/sqlean-{plat}.zip";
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
      homepage = "https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection";
      source = {
        kind = "github";
        repo = "MxIris-Reverse-Engineering/MachOSwiftSection";
        url = "https://github.com/MxIris-Reverse-Engineering/MachOSwiftSection/releases/download/{ver}/swift-section-{plat}.zip";
        platforms.aarch64-darwin = "macos-universal";
      };
    };
    tscli = {
      license = "mit";
      description = "Tailscale HTTP API command-line client for devices, keys, policy, and services";
      homepage = "https://github.com/jaxxstorm/tscli";
      source = {
        kind = "github";
        repo = "jaxxstorm/tscli";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/jaxxstorm/tscli/releases/download/v{ver}/tscli_{ver}_{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "darwin_arm64";
          x86_64-linux = "linux_amd64";
          aarch64-linux = "linux_arm64";
        };
      };
    };
    utiluti = {
      license = "asl20";
      description = "Native macOS file and URL application associations";
      homepage = "https://github.com/scriptingosx/utiluti";
      source = {
        kind = "github";
        repo = "scriptingosx/utiluti";
        prerelease = true;
        prefix = "v";
        url = "https://github.com/scriptingosx/utiluti/releases/download/v{ver}/utiluti-{ver}.pkg";
        platforms.aarch64-darwin = "";
      };
    };
    verapdf = {
      platformIndependent = true;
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
      homepage = "https://github.com/vega/vl-convert";
      source = {
        kind = "github";
        repo = "vega/vl-convert";
        prerelease = true;
        prefix = "v";
        unpack = true;
        url = "https://github.com/vega/vl-convert/releases/download/v{ver}/vl-convert_{plat}.zip";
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
      homepage = "https://github.com/visioncortex/vtracer";
      source = {
        kind = "github";
        repo = "visioncortex/vtracer";
        prerelease = true;
        url = "https://github.com/visioncortex/vtracer/releases/download/{ver}/vtracer-{plat}.tar.gz";
        platforms = {
          aarch64-darwin = "aarch64-apple-darwin";
          x86_64-linux = "x86_64-unknown-linux-musl";
          aarch64-linux = "aarch64-unknown-linux-musl";
        };
      };
    };
  };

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
      commands = [ "n8n-cli" ];
      tags = [
        "latest"
        "beta"
      ];
    };
    "@pnp/cli-microsoft365" = {
      pin = "m365-cli";
      commands = [ "m365" ];
      tags = [
        "latest"
        "next"
      ];
      env.CLIMICROSOFT365_NOUPDATE = "1";
    };
    "@tavily/cli" = {
      pin = "tavily-cli";
      commands = [ "tvly" ];
    };
    bambu-printer-mcp.env.BAMBU_MODEL = "h2d";
    cf.pin = "cloudflare-cf";
    ctx7.env.CTX7_TELEMETRY_DISABLED = "1";
    defuddle = { };
    hyperframes.env = {
      HYPERFRAMES_NO_TELEMETRY = "1";
      HYPERFRAMES_NO_UPDATE_CHECK = "1";
    };
    # Kept in npm-tools for VS Code oxfmt --lsp integration.
    oxfmt.pin = "oxfmt-npm";
  };

  dotnetToolDefs = {
    "Microsoft.AITools.BinlogMcp" = {
      pin = "binlog-mcp";
      id = "microsoft.aitools.binlogmcp";
      commands = [ "binlog-mcp" ];
      tfm = "net10.0";
      entryPoint = "Microsoft.AITools.BinlogMcp.dll";
    };
    "RoslynCodeLens.Mcp" = {
      pin = "roslyn-codelens-mcp";
      id = "roslyncodelens.mcp";
      commands = [ "roslyn-codelens-mcp" ];
      tfm = "net11.0";
      entryPoint = "RoslynCodeLens.dll";
    };
  };

  uvToolDefs = {
    afdko.commands = [
      "spot"
      "tx"
      "otfautohint"
      "makeotf"
      "ttxn"
      "sfntdiff"
    ];
    fontmake.extras = [ "pathops" ];
    foundrytools-cli.commands = [ "ftcli" ];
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
    nanoemoji = { };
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
    mcp-proxy-for-aws-cli = { };
    psd-tools = { };
    psd2svg = { };
    pymobiledevice3 = { };
    trafilatura = { };
  };

  extraExtensionSources = {
    zellij-forgot = {
      kind = "github";
      repo = "karimould/zellij-forgot";
      prerelease = true;
      url = "https://github.com/karimould/zellij-forgot/releases/download/{ver}/zellij_forgot.wasm";
    };
    debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp313-cp313-macosx_15_0_universal2.whl";
    };
    unreal-debugpy = {
      kind = "pypi";
      pkg = "debugpy";
      wheel = "cp311-cp311-macosx_15_0_universal2.whl";
    };
  };

  mkPackage =
    name:
    {
      source,
      platformIndependent ? false,
      version ? pins.${name}.version,
      stripRoot ? null,
      mainProgram ? name,
      ...
    }@args:
    let
      unpack = source.unpack or false;
      fmt = assetMeta unpack stripRoot;
    in
    removeAttrs args [
      "source"
      "stripRoot"
      "mainProgram"
    ]
    // {
      inherit version;
    }
    // (
      if platformIndependent then
        {
          inherit platformIndependent;
          asset = fmt { inherit (pins.${name}) url hash; };
        }
      else
        {
          assets = builtins.mapAttrs (_: fmt) pins.${name}.assets;
        }
    )
    // (if mainProgram != null then { inherit mainProgram; } else { });

  mkNpmTool =
    name:
    {
      pin ? name,
      commands ? [ name ],
      ...
    }@row:
    removeAttrs row [
      "pin"
      "tags"
    ]
    // {
      inherit commands;
      asset = {
        inherit (pins.${pin}) url hash;
      };
      inherit (pins.${pin}) version;
    };

  mkDotnetTool =
    _name:
    {
      pin,
      commands,
      tfm,
      entryPoint,
      ...
    }:
    {
      inherit commands tfm entryPoint;
      asset = {
        inherit (pins.${pin}) url hash;
      };
      inherit (pins.${pin}) version;
    };

  mkUvTool =
    name:
    {
      pin ? name,
      commands ? [ name ],
      withPins ? [ ],
      ...
    }@row:
    removeAttrs row [
      "pin"
      "withPins"
    ]
    // {
      inherit pin commands;
      inherit (pins.${pin}) version;
    }
    // (
      if withPins != [ ] then { withPackages = map (p: "${p}==${pins.${p}.version}") withPins; } else { }
    );

  toAttrSet = list: builtins.listToAttrs list;

  sources =
    builtins.mapAttrs (_: d: d.source) packageDefs
    // (
      builtins.attrValues psModuleDefs
      |> map (m: {
        name = m.pin;
        value = m.source;
      })
      |> toAttrSet
    )
    // extraExtensionSources
    // (
      builtins.attrNames npmToolDefs
      |> map (
        pkg:
        let
          d = npmToolDefs.${pkg};
        in
        {
          name = d.pin or pkg;
          value = {
            kind = "npm";
            inherit pkg;
          }
          // (if d ? tags then { inherit (d) tags; } else { });
        }
      )
      |> toAttrSet
    )
    // (
      builtins.attrValues dotnetToolDefs
      |> map (d: {
        name = d.pin;
        value = {
          kind = "nuget";
          inherit (d) id;
        };
      })
      |> toAttrSet
    )
    // (
      builtins.attrNames uvToolDefs
      |> map (
        pkg:
        let
          d = uvToolDefs.${pkg};
        in
        {
          name = d.pin or pkg;
          value =
            if d ? git then
              {
                kind = "git";
                url = d.git;
              }
            else
              {
                kind = "pypi";
                inherit pkg;
              };
        }
      )
      |> toAttrSet
    )
    // (
      builtins.attrValues uvToolDefs
      |> builtins.concatMap (d: d.withPins or [ ])
      |> map (pkg: {
        name = pkg;
        value = {
          kind = "pypi";
          inherit pkg;
        };
      })
      |> toAttrSet
    );
in
{
  inherit pins sources;

  packages = builtins.mapAttrs mkPackage packageDefs;

  extensions = {
    zellij-plugins.rows.zellij_forgot = {
      inherit (pins.zellij-forgot) url hash;
      permissions = [
        "ReadApplicationState"
        "ChangeApplicationState"
      ];
    };
    blender-modules.rows.debugpy = {
      inherit (pins.debugpy) version url hash;
    };
    unreal-modules.rows.debugpy = {
      inherit (pins.unreal-debugpy) version url hash;
    };
    duckdb-extensions.rows = {
      spatial = {
        load = true;
        assets = pins.duckdb.extensions.spatial;
      };
      excel = {
        load = true;
        assets = pins.duckdb.extensions.excel;
      };
      httpfs.assets = pins.duckdb.extensions.httpfs;
      sqlite_scanner.assets = pins.duckdb.extensions.sqlite_scanner;
      fts.assets = pins.duckdb.extensions.fts;
    };
    npm-tools.rows = builtins.mapAttrs mkNpmTool npmToolDefs;
    dotnet-tools.rows = builtins.mapAttrs mkDotnetTool dotnetToolDefs;
    uv-tools.rows = builtins.mapAttrs mkUvTool uvToolDefs;
  };
}
