#!/bin/bash
set -euo pipefail
umask 022
root=$(cd "$(dirname "$0")/.." && pwd)
mode=${1:-release}
configuration=release
app_name=Loffo
output=${LOFFO_BUILD_OUTPUT:-$root/build}
case "$mode" in
    debug) configuration=debug; app_name=Loffo-Debug ;;
    release) ;;
    distribution) output=${LOFFO_BUILD_OUTPUT:-$root/build/distribution-app} ;;
    *) echo 'Usage: build-app.sh [debug|release|distribution]' >&2; exit 2 ;;
esac
if [[ "$output" != /* ]]; then
    echo 'LOFFO_BUILD_OUTPUT must be an absolute path.' >&2
    exit 2
fi

signing_identity=${LOFFO_CODESIGN_IDENTITY:-}
keychain=${LOFFO_CODESIGN_KEYCHAIN:-}
case "$mode" in
    debug) signing_identity=${signing_identity:--} ;;
    release)
        if [ -z "$signing_identity" ] && [ "${LOFFO_ALLOW_ADHOC_RELEASE:-0}" = 1 ]; then
            signing_identity=-
        fi
        if [ -z "$signing_identity" ]; then
            identities=$(security find-identity -v -p codesigning ${keychain:+"$keychain"} \
                | awk '/Apple Development:/ { print $2 }')
            if [ -z "$identities" ] || [[ "$identities" = *$'\n'* ]]; then
                echo 'Select a stable identity with LOFFO_CODESIGN_IDENTITY or opt into a disposable build with LOFFO_ALLOW_ADHOC_RELEASE=1.' >&2
                exit 1
            fi
            signing_identity=$identities
        fi
        if [ "$signing_identity" = - ] && [ "${LOFFO_ALLOW_ADHOC_RELEASE:-0}" != 1 ]; then
            echo 'Ad-hoc Release builds require LOFFO_ALLOW_ADHOC_RELEASE=1.' >&2
            exit 1
        fi
        ;;
    distribution)
        if ! [[ "$signing_identity" =~ ^[0-9A-Fa-f]{40}$ ]]; then
            echo 'Set LOFFO_CODESIGN_IDENTITY to the SHA-1 hash of a Developer ID Application identity.' >&2
            exit 1
        fi
        if ! security find-identity -v -p codesigning ${keychain:+"$keychain"} \
            | awk -v identity="$signing_identity" \
                'toupper($2) == toupper(identity) && /"Developer ID Application:/ { found = 1 } END { exit !found }'; then
            echo 'The configured Developer ID Application identity is unavailable.' >&2
            exit 1
        fi
        if ! [[ "${LOFFO_RELEASE_VERSION:-}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ \
             && "${LOFFO_RELEASE_BUILD:-}" =~ ^[1-9][0-9]*$ ]]; then
            echo 'Use scripts/release-app.sh to set the distribution version and build number.' >&2
            exit 1
        fi
        ;;
esac

swift_options=(--package-path "$root/Apps/Loffo" -c "$configuration" --only-use-versions-from-resolved-file)
if [ -n "${LOFFO_SWIFT_SCRATCH_PATH:-}" ]; then
    swift_options+=(--scratch-path "$LOFFO_SWIFT_SCRATCH_PATH")
fi
swift build "${swift_options[@]}"
bin=$(swift build "${swift_options[@]}" --show-bin-path)
mkdir -p "$output"
app="$output/$app_name.app"
staging_directory=$(mktemp -d "$output/.Loffo-build.XXXXXX")
staging="$staging_directory/Loffo.app"
backup="$staging_directory/previous.app"
publish_lock="$output/.$app_name-publish.lock"
owns_publish_lock=false
mkdir -p "$staging/Contents/MacOS" "$staging/Contents/Resources"
cleanup() {
    if [ -d "$backup" ] && [ ! -e "$app" ]; then mv "$backup" "$app"; fi
    if [ "$owns_publish_lock" = true ]; then rm -f "$publish_lock"; fi
    rm -rf "$staging_directory"
}
trap cleanup EXIT

cp "$bin/Loffo" "$staging/Contents/MacOS/Loffo"
# Both SwiftPM backends emit these three product-owned bundles; a missing one is a broken app.
for module in LoffoDomain LoffoSyntax LoffoFeatures; do
    cp -R "$bin/LoffoKit_${module}.bundle" "$staging/Contents/Resources/"
done
transparent_icon="$root/designs/brand/loffo-symbol-transparent.png"
app_icon="$root/assets/brand/loffo-symbol-white-background.png"
iconset="$staging_directory/Loffo.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$app_icon" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$app_icon" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$staging/Contents/Resources/Loffo.icns"
sips -Z 256 "$transparent_icon" --out "$staging/Contents/Resources/LoffoMark.png" >/dev/null
cp "$root/LICENSE" "$staging/Contents/Resources/LICENSE"
cp "$root/scripts/loffo-cli.sh" "$staging/Contents/Resources/loffo-cli.sh"
chmod 755 "$staging/Contents/Resources/loffo-cli.sh"
plist="$staging/Contents/Info.plist"
cp "$root/Apps/Loffo/Info.plist" "$plist"
case "$mode" in
    debug)
        plutil -replace CFBundleIdentifier -string app.loffo.Loffo.debug "$plist"
        plutil -replace CFBundleName -string 'Loffo Debug' "$plist"
        plutil -replace CFBundleDisplayName -string 'Loffo Debug' "$plist"
        ;;
    release)
        if [ -n "${LOFFO_RELEASE_VERSION:-}" ]; then
            plutil -replace CFBundleShortVersionString -string "$LOFFO_RELEASE_VERSION" "$plist"
        fi
        if [ -n "${LOFFO_RELEASE_BUILD:-}" ]; then
            plutil -replace CFBundleVersion -string "$LOFFO_RELEASE_BUILD" "$plist"
        fi
        ;;
    distribution)
        plutil -replace CFBundleShortVersionString -string "$LOFFO_RELEASE_VERSION" "$plist"
        plutil -replace CFBundleVersion -string "$LOFFO_RELEASE_BUILD" "$plist"
        ;;
esac
printf 'APPL????' > "$staging/Contents/PkgInfo"

signing_flags=(--force --sign "$signing_identity")
if [ -n "$keychain" ]; then signing_flags+=(--keychain "$keychain"); fi
if [ "$mode" = distribution ]; then signing_flags+=(--options runtime --timestamp); fi
codesign "${signing_flags[@]}" "$staging" >/dev/null
if [ "$mode" = distribution ]; then
    signature=$(codesign -dv --verbose=4 "$staging" 2>&1)
    if [[ "$signature" != *"Authority=Developer ID Application:"* ]]; then
        echo 'Distribution requires signing with a Developer ID Application certificate.' >&2
        exit 1
    fi
fi
if [ "$mode" = release ] && [ "$signing_identity" = - ]; then
    echo 'Ad-hoc Release build. macOS folder authorization may not survive rebuilds.' >&2
fi
codesign --verify --deep --strict --verbose=2 "$staging" >/dev/null

if ! /usr/bin/shlock -p "$$" -f "$publish_lock"; then
    echo "Another build is installing $app_name.app." >&2
    exit 1
fi
owns_publish_lock=true
if [ -e "$app" ]; then
    mv "$app" "$backup"
fi
if ! mv "$staging" "$app"; then
    if [ -d "$backup" ]; then mv "$backup" "$app"; fi
    exit 1
fi
printf '%s\n' "$app"
