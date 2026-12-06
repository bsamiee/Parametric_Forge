cask "voicebox" do
  version "0.6.1"
  sha256 "f07d628072c9772f6d686cefa9038a694b774f4ea29ca9b420d673d548314be6"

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
