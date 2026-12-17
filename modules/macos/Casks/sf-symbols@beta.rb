# --- [CASK] -----------------------------------------------------------------------------

cask "sf-symbols@beta" do
  version "27.3"
  sha256 :no_check

  url "https://devimages-cdn.apple.com/design/resources/download/SF-Symbols-#{version}-Beta.dmg"
  name "SF Symbols Beta"
  desc "Tool that provides consistent, highly configurable symbols for apps"
  homepage "https://developer.apple.com/sf-symbols/"

  livecheck do
    url :homepage
    regex(/SF-Symbols-(\d+(?:\.\d+)*)-Beta\.dmg/i)
  end

  conflicts_with cask: "sf-symbols"
  depends_on macos: :sequoia

  pkg "SFSymbols.pkg"
  command_wrapper "sfsymbols",
                  executable: "#{appdir}/SF Symbols Beta.app/Contents/Executables/sfsymbols"

  uninstall quit:    "com.apple.SFSymbols-beta",
            pkgutil: "com.apple.pkg.SFSymbols"

  zap trash: [
    "~/Library/Preferences/com.apple.SFSymbols-beta.plist",
    "~/Library/Preferences/com.apple.SFSymbols.plist",
  ]
end
