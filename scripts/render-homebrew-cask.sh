#!/bin/sh
# Renders a ready-to-publish Homebrew Cask formula for a tagged Loffo GitHub Release.
# Usage: scripts/render-homebrew-cask.sh v0.2.0 <64-hex-sha256> [--notarized]
set -eu

if [ "$#" -lt 2 ]; then
    printf 'Usage: %s vMAJOR.MINOR.PATCH <sha256> [--notarized]\n' "$0" >&2
    exit 2
fi

tag=$1
sha=$2
notarized=${3:-}
version=${tag#v}

case "$sha" in
    [0-9a-f][0-9a-f][0-9a-f][0-9a-f]*)
        if [ "${#sha}" -ne 64 ]; then
            printf 'Expected a 64-character lowercase hex SHA-256 digest.\n' >&2
            exit 2
        fi
        ;;
    *)
        printf 'Expected a 64-character lowercase hex SHA-256 digest.\n' >&2
        exit 2
        ;;
esac

cat <<EOF
cask "loffo" do
  arch arm: "arm64"

  version "${version}"
  sha256 "${sha}"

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
EOF

if [ "$notarized" != "--notarized" ]; then
    cat <<'EOF'

  postflight do
    system_command "/usr/bin/xattr",
                   args: ["-dr", "com.apple.quarantine", "#{appdir}/Loffo.app"],
                   must_succeed: false
  end
EOF
fi

cat <<'EOF'

  zap trash: [
    "~/Library/Application Support/Loffo",
    "~/Library/Preferences/app.loffo.Loffo.plist",
    "~/Library/Saved Application State/app.loffo.Loffo.savedState",
  ]
end
EOF
