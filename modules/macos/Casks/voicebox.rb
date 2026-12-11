# --- [CASK] -----------------------------------------------------------------------------

cask "voicebox" do
  version "0.7.2"
  sha256 "1576171b2fc038e90f44d1adc24802b26e2fe222c3597ff838456f361b9acd13"

  url "https://github.com/jamiepine/voicebox/releases/download/v#{version}/Voicebox_aarch64.app.tar.gz"
  name "Voicebox"
  desc "Local voice studio with cloning, dictation and an HTTP MCP server"
  homepage "https://github.com/jamiepine/voicebox"

  livecheck do
    url "https://github.com/jamiepine/voicebox/releases/latest/download/latest.json"
    strategy :json do |json|
      json["version"] if json.dig("platforms", "darwin-aarch64")
    end
  end

  auto_updates true
  depends_on arch: :arm64
  depends_on :macos

  app "Voicebox.app"
  binary "#{appdir}/Voicebox.app/Contents/MacOS/voicebox-mcp"

  uninstall_postflight_steps do
    terminate_process "voicebox-server"
  end

  uninstall quit: "sh.voicebox.app"

  zap trash: [
    "~/Library/Application Support/sh.voicebox.app",
    "~/Library/Caches/sh.voicebox.app",
    "~/Library/WebKit/sh.voicebox.app",
  ]
end
