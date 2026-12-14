{ mkPnpmTools }:

# --- [PACKAGE] --------------------------------------------------------------------------

mkPnpmTools {
  root = ./.;
  hash = "sha256-eDD056Y+Ki9/ZgCpSf3rTrJFBPWZuQJStIqfrK/Pi5c=";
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
      env.AWWWARDS_MCP_ATTACH = "1";
      xdg = ''
        export AWWWARDS_CACHE_DIR="''${AWWWARDS_CACHE_DIR:-''${XDG_CACHE_HOME:-$HOME/.cache}/awwwards-mcp}"
      '';
    };
    ctx7.env.CTX7_TELEMETRY_DISABLED = "1";
    defuddle = { };
  };
  meta.description = "Cross-platform Node CLI tool bundle built from pnpm-lock.yaml";
}
