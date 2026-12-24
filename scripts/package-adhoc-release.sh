#!/bin/bash
set -euo pipefail
umask 022
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

tag=${1:-}
version_part='(0|[1-9][0-9]*)'
tag_format="^v$version_part\.$version_part\.$version_part(-preview\.[1-9][0-9]*)?$"
if [ "$#" -ne 1 ] || ! [[ "$tag" =~ $tag_format ]]; then
    echo 'Usage: package-adhoc-release.sh vMAJOR.MINOR.PATCH[-preview.N]' >&2
    exit 2
fi
if [ "$(git rev-parse --is-shallow-repository)" = true ]; then
    echo 'Packaging a release requires a full checkout to calculate the build number.' >&2
    exit 1
fi

revision=$(git rev-parse --verify HEAD)
if ! tag_revision=$(git rev-parse --verify "refs/tags/$tag^{commit}") || [ "$tag_revision" != "$revision" ]; then
    echo "The checkout must be at tag $tag." >&2
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo 'Packaging a release requires a clean checkout.' >&2
    exit 1
fi

output=${LOFFO_RELEASE_OUTPUT:-$root/build/releases}
if [[ "$output" != /* ]]; then
    echo 'LOFFO_RELEASE_OUTPUT must be an absolute path.' >&2
    exit 2
fi
mkdir -p "$output"
work=$(mktemp -d "$output/.Loffo-adhoc-release.XXXXXX")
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

# Explicitly force ad-hoc signing so no personal Apple Development identity is embedded.
LOFFO_ALLOW_ADHOC_RELEASE=1 \
LOFFO_CODESIGN_IDENTITY=- \
LOFFO_RELEASE_VERSION="$version" \
LOFFO_RELEASE_BUILD="$build" \
LOFFO_BUILD_OUTPUT="$work/app" \
    scripts/build-app.sh release

app="$work/app/Loffo.app"
architecture=$(lipo -archs "$app/Contents/MacOS/Loffo")
if [ "$architecture" != arm64 ]; then
    echo 'This release targets Apple silicon. Build on an arm64 Mac.' >&2
    exit 1
fi

signature=$(codesign -dv --verbose=4 "$app" 2>&1)
if [[ "$signature" != *"Signature=adhoc"* ]] || [[ "$signature" == *"Authority="* ]]; then
    echo 'Refusing to package a bundle with a non-ad-hoc or personal signing identity.' >&2
    exit 1
fi

codesign --verify --deep --strict --verbose=2 "$app" >/dev/null
python3 -B performance/test-bundle-integrity.py "$app"

archive="Loffo-${tag#v}-$architecture.zip"
mkdir "$work/artifacts"
ditto -c -k --sequesterRsrc --keepParent "$app" "$work/artifacts/$archive"
executable_sum=$(shasum -a 256 "$app/Contents/MacOS/Loffo")
(
    cd "$work/artifacts"
    shasum -a 256 "$archive" > SHA256SUMS
    printf 'Tag: %s\nCommit: %s\nBundle build: %s\nArchitecture: %s\nSigning: ad-hoc\nExecutable SHA-256: %s\n' \
        "$tag" "$revision" "$build" "$architecture" "${executable_sum%% *}" > BUILD-INFO.txt
)

# Verify the packed ZIP round-trips cleanly with matching checksum and signature.
mkdir "$work/verify"
(cd "$work/artifacts" && shasum -a 256 -c SHA256SUMS >/dev/null)
ditto -x -k "$work/artifacts/$archive" "$work/verify"
codesign --verify --deep --strict "$work/verify/Loffo.app" >/dev/null
extracted_sum=$(shasum -a 256 "$work/verify/Loffo.app/Contents/MacOS/Loffo")
if [ "${extracted_sum%% *}" != "${executable_sum%% *}" ]; then
    echo 'Extracted executable SHA-256 mismatch.' >&2
    exit 1
fi

mv "$work/artifacts" "$destination"
printf '%s\n' "$destination"
