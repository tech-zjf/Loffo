cask "loffo" do
  arch arm: "arm64"

  version "0.2.0"
  sha256 :no_check # Replace via `scripts/render-homebrew-cask.sh vX.Y.Z <sha256>` on release

  url "https://github.com/tech-zjf/Loffo/releases/download/v#{version}/Loffo-#{version}-#{arch}.zip"
  name "Loffo"
  desc "Read-only native macOS code reader, live Git diff reviewer, and AI coding companion"
  homepage "https://github.com/tech-zjf/Loffo"

  livecheck do
    url :url
    strategy :github_latest
  end

  depends_on macos: ">= :sonoma"
  depends_on arch: :arm64

  app "Loffo.app"
  binary "#{appdir}/Loffo.app/Contents/Resources/loffo-cli.sh", target: "loffo"

  postflight do
    # Remove once Developer ID notarization is enabled in the distribution environment.
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/Loffo.app"],
                   must_succeed: false
  end

  zap trash: [
    "~/Library/Application Support/Loffo",
    "~/Library/Preferences/app.loffo.Loffo.plist",
    "~/Library/Saved Application State/app.loffo.Loffo.savedState",
  ]
end
