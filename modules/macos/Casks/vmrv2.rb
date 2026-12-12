# --- [CASK] -----------------------------------------------------------------------------

cask "vmrv2" do
  version "1.8.8"
  sha256 "0670949e914d411bcdc2964fb02103b674b5082424cdffb1e36d65209ee56d47"

  url "https://github.com/ggarra13/mrv2/releases/download/v#{version}/vmrv2-v#{version}-Darwin-arm64.dmg"
  name "vmrv2"
  desc "Vulkan flipbook player and review tool for EXR, ProRes, OCIO and OTIO"
  homepage "https://github.com/ggarra13/mrv2"

  livecheck do
    url :url
    # The published 1.8.7 arm64 DMG fails macOS disk image checksum verification.
    regex(/^v?((?!1\.8\.7$)\d+(?:\.\d+)+)$/i)
    strategy :github_releases
  end

  depends_on arch: :arm64
  depends_on formula: "libidn2"
  depends_on macos: :monterey

  app "vmrv2.app"
  # The bundle's MacOS launcher resolves its folder without following symlinks, mrv2.sh follows them
  binary "#{appdir}/vmrv2.app/Contents/Resources/bin/mrv2.sh", target: "vmrv2"

  zap trash: [
    "~/.filmaura",
    "~/Library/Preferences/com.vmrv2.vmrv2.plist",
    "~/Library/Saved Application State/com.vmrv2.vmrv2.savedState",
  ]
end
