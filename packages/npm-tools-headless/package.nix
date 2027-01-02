{
  chromeHeadlessShell,
  fetchurl,
  lib,
  mkPnpmTools,
  playwright-driver,
  stdenv,
}:
let
  inherit (stdenv.hostPlatform) isDarwin node;
  browsers = playwright-driver.selectBrowsers {
    withChromium = false;
    withFirefox = false;
    withWebkit = false;
  };

  keytarVersion = "7.9.0";
  keytarBinding = fetchurl {
    url = "https://github.com/atom/node-keytar/releases/download/v${keytarVersion}/keytar-v${keytarVersion}-napi-v3-darwin-${node.arch}.tar.gz";
    hash =
      {
        arm64 = "sha256-GV8IVeJvg+DWHiKNG2HHdpuqmTJEUY3Jh52dVxBMfOw=";
      }
      .${node.arch};
  };
in

# --- [PACKAGE] --------------------------------------------------------------------------

(mkPnpmTools {
  root = ./.;
  hash = "sha256-9pWEKF7u17E4q4KMXZRhiGjD+bsGUyZiZZL7YP+83tw=";
  tools = {
    mcp-inspector = {
      commands = [
        "mcp-inspector"
        "mcpdo"
      ];
      xdg = ''
        export MCP_STORAGE_DIR="''${MCP_STORAGE_DIR:-''${XDG_STATE_HOME:-$HOME/.local/state}/mcp-inspector}"
        export MCP_CATALOG_PATH="''${MCP_CATALOG_PATH:-''${XDG_CONFIG_HOME:-$HOME/.config}/mcp-inspector/mcp.json}"
      '';
    };
    n8n-cli = { };
    m365.env.CLIMICROSOFT365_NOUPDATE = "1";
    tvly = { };
    awwwards-mcp = {
      commands = [
        "awwwards-mcp"
        "awwwards-index"
        "awwwards-verify"
        "awwwards-build-project"
      ];
      env = {
        AEGON_BROWSER = chromeHeadlessShell;
        AWWWARDS_MCP_ATTACH = "1";
      };
      xdg = ''
        export AWWWARDS_CACHE_DIR="''${AWWWARDS_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/awwwards-mcp}"
        export PLAYWRIGHT_BROWSERS_PATH="${browsers}"
      '';
    };
    ctx7.env.CTX7_TELEMETRY_DISABLED = "1";
    defuddle = { };
  };
  meta.description = "Cross-platform Node CLI tool bundle built from pnpm-lock.yaml";
}).overrideAttrs
  (old: {
    postInstall =
      (old.postInstall or "")
      + ''
        substituteInPlace "$out/lib/${old.pname}/node_modules/@pnp/cli-microsoft365/dist/auth/"{FileTokenStorage,msalCachePlugin}.js \
          --replace-fail "os.homedir(), '.cli-m365-" "process.env.XDG_STATE_HOME ?? path.join(os.homedir(), '.local', 'state'), 'cli-m365-"
        # awwwards-mcp imports playwright without declaring it, and resolves it from the hoisted folder beside its browsers' driver
        ln -s ${playwright-driver} "$out/lib/${old.pname}/node_modules/.pnpm/node_modules/playwright"
      ''
      + lib.optionalString isDarwin ''
        tar -xzf "${keytarBinding}" \
          -C "$out/lib/${old.pname}/node_modules/.pnpm/keytar@${keytarVersion}/node_modules/keytar" \
          build/Release/keytar.node
      '';
  })
