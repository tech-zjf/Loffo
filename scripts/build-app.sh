#!/bin/bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
configuration=${1:-release}
case "$configuration" in debug|release) ;; *) echo 'Usage: build-app.sh [debug|release]' >&2; exit 2;; esac

app_name=Loffo
if [ "$configuration" = debug ]; then
    app_name=Loffo-Debug
fi
app="$root/build/$app_name.app"

signing_identity=${LOFFO_CODESIGN_IDENTITY:-}
if [ -z "$signing_identity" ]; then
    development_identities=$(security find-identity -v -p codesigning \
        | awk '/Apple Development:/ { print $2 }')
    identity_count=$(printf '%s\n' "$development_identities" | awk 'NF { count += 1 } END { print count + 0 }')
    if [ "$identity_count" -eq 1 ]; then
        signing_identity=$(printf '%s\n' "$development_identities" | awk 'NF { print; exit }')
    elif [ "$identity_count" -gt 1 ]; then
        echo 'Multiple valid Apple Development identities were found. Set LOFFO_CODESIGN_IDENTITY to select one stable identity.' >&2
        exit 1
    fi
fi

allow_adhoc=false
if [ -z "$signing_identity" ]; then
    if [ "$configuration" = release ] && [ "${LOFFO_ALLOW_ADHOC_RELEASE:-0}" != 1 ]; then
        echo 'Release build requires a stable Apple Development identity. Set LOFFO_CODESIGN_IDENTITY or explicitly set LOFFO_ALLOW_ADHOC_RELEASE=1 for a disposable build.' >&2
        exit 1
    fi
    allow_adhoc=true
fi

swift build --package-path "$root/Apps/Loffo" -c "$configuration" --only-use-versions-from-resolved-file
bin=$(swift build --package-path "$root/Apps/Loffo" -c "$configuration" --show-bin-path)
mkdir -p "$root/build"
staging_directory=$(mktemp -d "$root/build/.Loffo-build.XXXXXX")
staging="$staging_directory/Loffo.app"
backup="$staging_directory/previous.app"
publish_lock="$root/build/.$app_name-publish.lock"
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
cp "$root/Apps/Loffo/Info.plist" "$staging/Contents/Info.plist"
printf 'APPL????' > "$staging/Contents/PkgInfo"

if [ "$allow_adhoc" = false ]; then
    # Stable signing identity and identifier let macOS retain the folder authorization.
    codesign --force --sign "$signing_identity" "$staging" >/dev/null
    signature=$(codesign -dv --verbose=4 "$staging" 2>&1)
    if [[ "$signature" == *$'Signature=adhoc'* ]]; then
        echo 'The configured signing identity produced an ad-hoc signature; refusing the build.' >&2
        exit 1
    fi
else
    codesign --force --sign - "$staging" >/dev/null
    if [ "$configuration" = release ]; then
        echo 'Warning: explicitly allowed ad-hoc Release build; macOS folder authorization may not survive rebuilds.' >&2
    fi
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
