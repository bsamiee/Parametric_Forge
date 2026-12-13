# --- [CASK] -----------------------------------------------------------------------------

cask "f3d-app" do
  version "4.0.1"
  sha256 "c4da4af7062146899c7e64ad13c4f306ff00fdb8d714c80137f6d94bba3f101f"

  url "https://github.com/f3d-app/f3d/releases/download/v#{version}/F3D-#{version}-macOS-arm64-raytracing.dmg"
  name "F3D"
  desc "Viewer and offscreen renderer for glTF, USD, FBX, Alembic, STL, and Draco"
  homepage "https://f3d.app/"

  livecheck do
    url :url
    regex(/\AF3D-(\d+(?:\.\d+)+)-macOS-arm64-raytracing\.dmg\z/i)
    strategy :github_latest do |release, regex|
      release_version = release.fetch("tag_name").delete_prefix("v")
      release_version if release.fetch("assets").any? { |asset| asset.fetch("name")[regex, 1] == release_version }
    end
  end

  depends_on arch: :arm64
  depends_on macos: :sonoma

  app "F3D.app"
  binary "#{appdir}/F3D.app/Contents/MacOS/f3d"

  postflight_steps do
    run "/usr/bin/xattr",
        args:           ["-dr", "com.apple.quarantine", "{{appdir}}/F3D.app"],
        writable_paths: ["F3D.app"],
        writable_base:  :appdir
  end

  zap trash: [
    "~/Library/Application Support/f3d",
    "~/Library/Caches/f3d",
    "~/Library/Saved Application State/app.f3d.F3D.savedState",
  ]
end
