#!/bin/bash
set -euo pipefail
umask 022
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

tag=${1:-}
version_part='(0|[1-9][0-9]*)'
tag_format="^v$version_part\.$version_part\.$version_part(-preview\.[1-9][0-9]*)?$"
if [ "$#" -ne 1 ] || ! [[ "$tag" =~ $tag_format ]]; then
    echo 'Usage: release-app.sh vMAJOR.MINOR.PATCH[-preview.N]' >&2
    exit 2
fi
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo 'Distribution requires a full checkout to calculate the build number.' >&2
    exit 1
fi

revision=$(git rev-parse --verify HEAD)
if ! tag_revision=$(git rev-parse --verify "refs/tags/$tag^{commit}") || [ "$tag_revision" != "$revision" ]; then
    echo "The checkout must be at tag $tag." >&2
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo 'Distribution requires a clean checkout.' >&2
    exit 1
fi

: "${LOFFO_NOTARY_PROFILE:?Set this to a notarytool Keychain profile name.}"
output=${LOFFO_RELEASE_OUTPUT:-$root/build/releases}
if [[ "$output" != /* ]]; then
    echo 'LOFFO_RELEASE_OUTPUT must be an absolute path.' >&2
    exit 2
fi
mkdir -p "$output"
work=$(mktemp -d "$output/.Loffo-release.XXXXXX")
destination="$output/$tag"
publish_lock="$output/.$tag-publish.lock"
owns_publish_lock=false
cleanup() {
    if [ "$owns_publish_lock" = true ]; then rm -f "$publish_lock"; fi
    rm -rf "$work"
}
trap cleanup EXIT
if ! /usr/bin/shlock -p "$$" -f "$publish_lock"; then
    echo "Another build is preparing $tag." >&2
    exit 1
fi
owns_publish_lock=true
if [ -e "$destination" ] || [ -L "$destination" ]; then
    echo "Release artifacts already exist at $destination." >&2
    exit 1
fi

version=${tag#v}
version=${version%-preview.*}
build=$(git rev-list --count HEAD)
LOFFO_RELEASE_VERSION=$version LOFFO_RELEASE_BUILD=$build LOFFO_BUILD_OUTPUT="$work/app" \
    scripts/build-app.sh distribution
app="$work/app/Loffo.app"
architecture=$(lipo -archs "$app/Contents/MacOS/Loffo")
if [ "$architecture" != arm64 ]; then
    echo 'This distribution targets Apple silicon. Build on an arm64 Mac.' >&2
    exit 1
fi

notary_options=(--keychain-profile "$LOFFO_NOTARY_PROFILE")
if [ -n "${LOFFO_CODESIGN_KEYCHAIN:-}" ]; then
    notary_options+=(--keychain "$LOFFO_CODESIGN_KEYCHAIN")
fi
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/submit.zip"
xcrun notarytool submit "$work/submit.zip" "${notary_options[@]}" \
    --no-wait --output-format plist > "$work/submission.plist"
submission=$(plutil -extract id raw "$work/submission.plist")
printf 'Apple notarization submission %s\n' "$submission"
xcrun notarytool wait "$submission" "${notary_options[@]}" \
    --timeout 20m --output-format plist > "$work/result.plist"
status=$(plutil -extract status raw "$work/result.plist")
if [ "$status" != Accepted ]; then
    echo "Apple returned '$status' for notarization $submission." >&2
    xcrun notarytool log "$submission" "${notary_options[@]}" >&2
    exit 1
fi
xcrun stapler staple "$app"

archive="Loffo-${tag#v}-$architecture.zip"
mkdir "$work/artifacts"
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/artifacts/$archive"
executable_sum=$(shasum -a 256 "$app/Contents/MacOS/Loffo")
(
    cd "$work/artifacts"
    shasum -a 256 "$archive" > SHA256SUMS
    printf 'Tag: %s\nCommit: %s\nBundle build: %s\nArchitecture: %s\nNotarization: %s\nExecutable SHA-256: %s\n' \
        "$tag" "$revision" "$build" "$architecture" "$submission" "${executable_sum%% *}" > BUILD-INFO.txt
)
read -r archive_hash _ < "$work/artifacts/SHA256SUMS"
python3 scripts/verify-release-archive.py "$work/artifacts" "$tag" "$revision" --expected-archive-sha256 "$archive_hash"
mv "$work/artifacts" "$destination"
printf '%s\n' "$destination"
