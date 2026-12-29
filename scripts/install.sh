#!/bin/sh
set -eu

REPO="tech-zjf/Loffo"
APP_NAME="Loffo.app"
EXPECTED_BUNDLE_ID="app.loffo.Loffo"

fail() {
    printf 'loffo install: %s\n' "$1" >&2
    exit 1
}

if [ "$(uname -s)" != "Darwin" ]; then
    fail "Loffo only supports macOS."
fi

arch=$(uname -m)
if [ "$arch" != "arm64" ]; then
    fail "Prebuilt releases currently target Apple Silicon (arm64); detected $arch."
fi

macos_major=$(sw_vers -productVersion | awk -F. '{ print $1 }')
if [ -z "$macos_major" ] || [ "$macos_major" -lt 14 ]; then
    fail "Loffo requires macOS 14 or later (detected $(sw_vers -productVersion))."
fi

tag="${LOFFO_VERSION:-}"
if [ -z "$tag" ]; then
    if [ -n "${LOFFO_RELEASE_BASE_URL:-}" ]; then
        fail "Set LOFFO_VERSION when using LOFFO_RELEASE_BASE_URL."
    fi
    latest_url=$(curl --disable -fsSLI --proto '=https' --proto-redir '=https' \
        -o /dev/null -w '%{url_effective}' "https://github.com/${REPO}/releases/latest") \
        || fail "Could not resolve the latest GitHub release for ${REPO}."
    case "$latest_url" in
        *"/releases/tag/"*)
            tag=${latest_url##*/releases/tag/}
            ;;
        *)
            fail "No published GitHub release found yet for ${REPO}."
            ;;
    esac
fi

case "$tag" in
    v[0-9]*.[0-9]*.[0-9]*)
        ;;
    *)
        fail "Invalid version tag '$tag' (expected format: vMAJOR.MINOR.PATCH)."
        ;;
esac

version=${tag#v}
archive="Loffo-${version}-arm64.zip"
base_url="${LOFFO_RELEASE_BASE_URL:-https://github.com/${REPO}/releases/download/${tag}}"

if [ -n "${LOFFO_RELEASE_BASE_URL:-}" ] && [ "${LOFFO_ALLOW_LOCAL_SOURCE:-0}" != "1" ]; then
    case "$base_url" in
        https://*) ;;
        *) fail "LOFFO_RELEASE_BASE_URL must use https://." ;;
    esac
fi

install_dir="${LOFFO_INSTALL_DIR:-}"
if [ -z "$install_dir" ]; then
    if [ -w "/Applications" ]; then
        install_dir="/Applications"
    else
        install_dir="${HOME}/Applications"
    fi
fi
mkdir -p "$install_dir" || fail "Cannot create install directory: $install_dir"
if [ ! -w "$install_dir" ]; then
    fail "Install directory is not writable: $install_dir (set LOFFO_INSTALL_DIR=\$HOME/Applications to install per-user)."
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/loffo-install.XXXXXX")
dest="${install_dir}/${APP_NAME}"
backup=""
cleanup() {
    if [ -n "$backup" ] && [ -d "$backup" ] && [ ! -e "$dest" ]; then
        mv "$backup" "$dest" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT INT TERM

download() {
    url=$1
    out=$2
    if [ "${LOFFO_ALLOW_LOCAL_SOURCE:-0}" = "1" ]; then
        curl --disable -fsSL --max-time 300 -o "$out" "$url"
    else
        curl --disable -fsSL --proto '=https' --proto-redir '=https' --max-time 300 -o "$out" "$url"
    fi
}

printf 'Downloading Loffo %s (%s)...\n' "$tag" "$archive"
download "${base_url}/SHA256SUMS" "${work}/SHA256SUMS" \
    || fail "Failed to download SHA256SUMS for ${tag}."
download "${base_url}/${archive}" "${work}/${archive}" \
    || fail "Failed to download ${archive} for ${tag}."

printf 'Verifying SHA-256 checksum...\n'
expected_sum=$(awk -v target="$archive" '$2 == target { print $1; exit }' "${work}/SHA256SUMS")
if [ -z "$expected_sum" ]; then
    fail "Checksum entry for ${archive} not found in SHA256SUMS."
fi
actual_sum=$(shasum -a 256 "${work}/${archive}" | awk '{ print $1 }')
if [ "$actual_sum" != "$expected_sum" ]; then
    fail "SHA-256 checksum mismatch for ${archive} (expected ${expected_sum}, got ${actual_sum})."
fi

mkdir -p "${work}/extract"
ditto -x -k "${work}/${archive}" "${work}/extract"
staged="${work}/extract/${APP_NAME}"
if [ ! -d "$staged" ]; then
    fail "Archive did not contain ${APP_NAME}."
fi

bundle_id=$(plutil -extract CFBundleIdentifier raw "${staged}/Contents/Info.plist" 2>/dev/null || true)
if [ "$bundle_id" != "$EXPECTED_BUNDLE_ID" ]; then
    fail "Unexpected bundle identifier '${bundle_id}' (expected '${EXPECTED_BUNDLE_ID}')."
fi
codesign --verify --deep --strict "$staged" >/dev/null 2>&1 \
    || fail "Code signature verification failed for ${APP_NAME}."

# Remove quarantine attributes if present so local ad-hoc builds open directly.
xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true

if [ -e "$dest" ]; then
    backup="${work}/previous.app"
    mv "$dest" "$backup"
fi
mv "$staged" "$dest"
backup=""

cli_source="${dest}/Contents/Resources/loffo-cli.sh"
cli_installed=""
if [ -f "$cli_source" ]; then
    cli_bin_dir="${LOFFO_BIN_DIR:-${HOME}/.local/bin}"
    if mkdir -p "$cli_bin_dir" 2>/dev/null && [ -w "$cli_bin_dir" ]; then
        ln -sf "$cli_source" "${cli_bin_dir}/loffo" 2>/dev/null && cli_installed="${cli_bin_dir}/loffo" || true
    fi
fi

printf '\nInstalled Loffo %s to %s\n' "$tag" "$dest"
printf 'Archive SHA-256: %s\n' "$actual_sum"
if [ -n "$cli_installed" ]; then
    printf 'CLI installed: %s (usage: loffo .  or  loffo path/to/file:42)\n' "$cli_installed"
fi
printf 'Launch with: open -a "%s"\n' "$dest"
