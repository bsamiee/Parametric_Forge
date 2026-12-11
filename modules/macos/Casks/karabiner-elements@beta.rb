# --- [CASK] -----------------------------------------------------------------------------

cask "karabiner-elements@beta" do
  version "17.0.3"
  sha256 "d0197b40d207e1616c0404ccc459d5215c13aa271c24868d15e660fbb9d9ed45"

  url "https://github.com/pqrs-org/Karabiner-Elements/releases/download/beta/Karabiner-Elements-#{version}.dmg"
  name "Karabiner Elements Beta"
  desc "Keyboard customiser on the beta release channel"
  homepage "https://karabiner-elements.pqrs.org/"

  livecheck do
    url "https://appcast.pqrs.org/karabiner-elements-appcast-devel.xml"
    strategy :sparkle
  end

  auto_updates true
  conflicts_with cask: "karabiner-elements"
  depends_on macos: :ventura

  pkg "Karabiner-Elements.pkg"
  binary "/Applications/Karabiner-Elements.app/Contents/Helpers/karabiner_cli"

  uninstall early_script: {
              executable: "/Library/Application Support/org.pqrs/Karabiner-DriverKit-VirtualHIDDevice/scripts/uninstall/remove_files.sh",
              sudo:       true,
            },
            launchctl:    [
              "org.pqrs.karabiner.agent.karabiner_grabber",
              "org.pqrs.karabiner.agent.karabiner_observer",
              "org.pqrs.karabiner.karabiner_console_user_server",
              "org.pqrs.karabiner.karabiner_grabber",
              "org.pqrs.karabiner.karabiner_observer",
              "org.pqrs.karabiner.karabiner_session_monitor",
              "org.pqrs.karabiner.NotificationWindow",
              "org.pqrs.service.agent.Karabiner-Console-User-Server-v3",
              "org.pqrs.service.agent.Karabiner-Core-Service-v3",
            ],
            quit:         "org.pqrs.Karabiner-Elements.Settings",
            signal:       [
              ["TERM", "org.pqrs.Karabiner-Menu"],
              ["TERM", "org.pqrs.Karabiner-NotificationWindow"],
            ],
            script:       {
              executable: "/Applications/Karabiner-Elements.app/Contents/Resources/uninstall_core.sh",
              sudo:       true,
            },
            pkgutil:      [
              "org.pqrs.Karabiner-DriverKit-VirtualHIDDevice",
              "org.pqrs.Karabiner-Elements",
            ],
            delete:       "/Library/Application Support/org.pqrs"

  zap trash: [
    "~/.config/karabiner",
    "~/.local/share/karabiner",
    "~/Library/Application Scripts/org.pqrs.Karabiner-VirtualHIDDevice-Manager",
    "~/Library/Application Support/Karabiner-Elements",
    "~/Library/Caches/org.pqrs.Karabiner-Elements.Updater",
    "~/Library/Containers/org.pqrs.Karabiner-VirtualHIDDevice-Manager",
    "~/Library/HTTPStorages/org.pqrs.Karabiner-Elements.Settings",
    "~/Library/Preferences/org.pqrs.Karabiner-Elements.Settings.plist",
    "~/Library/Preferences/org.pqrs.Karabiner-Elements.Updater.plist",
  ]
end
