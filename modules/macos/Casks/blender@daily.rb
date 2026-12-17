# --- [CASK] -----------------------------------------------------------------------------

cask "blender@daily" do
  version :latest
  sha256 :no_check

  url "https://builder.blender.org/download/daily/?action=download&platform=darwin&architecture=arm64&release_cycle=alpha"
  name "Blender Daily"
  desc "3D creation suite at the newest daily build of the main branch"
  homepage "https://builder.blender.org/download/daily/"

  conflicts_with cask: [
    "blender",
    "blender@lts",
  ]
  depends_on arch: :arm64
  depends_on macos: :ventura

  app "Blender.app"
  command_wrapper "blender",
                  executable: "#{appdir}/Blender.app/Contents/MacOS/Blender"

  preflight_steps do
    set_permissions "*.app/Contents/Resources", "a-w"
  end

  uninstall quit: "org.blenderfoundation.blender"

  zap trash: [
    "~/Library/Application Support/Blender",
    "~/Library/Caches/Blender",
    "~/Library/Saved Application State/org.blenderfoundation.blender.savedState",
  ]
end
