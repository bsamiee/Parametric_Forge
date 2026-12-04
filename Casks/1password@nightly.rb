cask "1password@nightly" do
  version :latest
  sha256 :no_check

  url "https://c.1password.com/dist/1P/mac8/1Password-latest.NIGHTLY-aarch64.zip"
  name "1Password Nightly"
  desc "Password manager"
  homepage "https://1password.com/"

  conflicts_with cask: [
    "1password",
    "1password@beta",
  ]
  depends_on arch: :arm64
  depends_on :macos

  app "1Password.app"

  uninstall launchctl: [
              "2BUA8C4S2C.com.1password.browser-helper",
              "com.1password.1password-launcher",
            ],
            quit:      "com.1password.1password"

  zap trash: [
    "~/Library/Application Scripts/2BUA8C4S2C.com.1password*",
    "~/Library/Application Scripts/com.1password.1password-launcher",
    "~/Library/Application Scripts/com.1password.browser-support",
    "~/Library/Application Support/1Password",
    "~/Library/Application Support/CrashReporter/1Password*",
    "~/Library/Containers/2BUA8C4S2C.com.1password.browser-helper",
    "~/Library/Containers/com.1password.1password*",
    "~/Library/Containers/com.1password.browser-support",
    "~/Library/Group Containers/2BUA8C4S2C.com.1password",
    "~/Library/Preferences/com.1password.1password.plist",
    "~/Library/Preferences/group.com.1password.plist",
    "~/Library/Saved Application State/com.1password.1password.savedState",
  ]
end
